# Adamas Local Generic Inference SDD

**Status.** G1 implements candidate-local scalar applicability with pending
argument types in the internal HIR path. G2 adds explicit binders to the
experimental `.adm` profile and preserves them through declaration
inventory in bare, Array, and callback restrictions. G3 checks invariant
Array restrictions and closed root-class ancestry in the local HIR matcher.
G4a checks rigid scalar composition in the selected Adamas root graph.
G4b checks contextual integer and array literals for one HIR candidate.
G4c checks contextual unary callbacks, scalar captures and synchronous use
in local HIR. G4d checks named constraints, direct conformance and
declaration-bound calls in that same HIR profile. G5 derives the signature
of a private parameter forwarder and executes its scalar instances.
G6a checks concrete static array keys in HIR and specializes scheduled
value structs with stored array extents. G6b exports these value
templates across explicit Adamas module imports. G6c checks a move-only
generic struct with one owned buffer in the hosted scheduler.
[G6d](#g6d-multiple-owners-and-field-moves) extends this model to
independent fields, inferred reads and ordered partial cleanup.
[G6e](#g6e-inferred-loan-ends) infers when the last use of a named
slice or struct loan permits a refill, move or release.
[G6f](#g6f-conditional-moves-and-drop-at-joins) checks conditional moves
and releases per leaf across scheduled branches.
[G6g](#g6g-ownership-across-loops-and-scopes) checks transfers at
loop exits and scope cancellation.
[G6h](#g6h-reinitializing-a-moved-field) restores a vacant field before
a loop repeats and accounts for each generation in cleanup and heap bounds.
[G6i](#g6i-reinitializing-an-owning-subtree) restores a whole nested
field after a partial move and preserves runtime drop order.
[G6j](#g6j-reinitializing-a-local-owning-structure) restores the original
local or worker parameter after a whole or partial transfer.
[G6k](#g6k-whole-structure-initialization-after-conditional-moves)
allows the moved fields to differ across continuing branches.
[G6l](#g6l-conditional-restoration-of-nested-structures) applies the same
rule inside a nested field while protecting its ancestors and siblings.
[G6m](#g6m-last-uses-in-nested-loops) distinguishes the targets of loop
jumps and scope cancellation when computing the last read of a loan.
[G6n](#g6n-loans-under-shadowing) distinguishes a use of an inner
binding from a later read of the outer loan with the same name.
[G6o](#g6o-last-uses-across-task-scope-exits) follows returns and loop
jumps through task scopes while preserving cancellation paths.
[G6p](#g6p-reachable-loan-uses) counts only reads and exits on
paths that the structured last-use analysis considers possible.
[G6q](#g6q-known-local-values-in-loan-analysis) follows known local
values to the point where a condition, guard or match reads them.
[G6r](#g6r-branch-facts-in-loan-analysis) uses facts implied by each
condition to check which later reads can still execute.
[G6s](#g6s-relations-between-locals) follows comparisons and value
copies between locals even when neither value is known.
[G6t](#g6t-stored-boolean-origins) remembers what a local flag tested
while its inputs remain unchanged.
See the [language frontier](ADAMAS_LANGUAGE_EVOLUTION_SDD.md) and
[implementation plan](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6t-verification).

## Goal and starting point

A call should follow from its signature, the types of its inputs, and
a small amount of enclosing context. Annotations should make a stuck call
clearer. A new caller elsewhere should leave an existing call's inferred
substitution and an exported signature unchanged. The same checked
signature should support a cold build, a diagnostic, and later cache reuse.

The bounded v2 baseline is the [cold typed-call lane](COLD_TYPED_CALL_DEMAND_SDD.md).
Its formal matcher accepts source-owned root positional `forall` candidates
with direct type-variable restrictions and already-typed actuals. The
native lane checks and executes eligible `Int32`/`Bool` specializations
for calls with a single admitted candidate. The source inventory, macro disposition, candidate
reconciliation and body checks still govern admission. The explicit Adamas
spelling shares this scalar input matcher with Crystal `forall`.

## G4a. Rigid scalar composition

The first question is whether a declaration is valid for every type allowed
by its signature. The two versions of `relay` below give the same answer
for the call `relay(1_i32)`. Only the first is valid for `Bool` as well.

```text
def same(a : type T, b : T) -> T
  a
end

def relay(x : type U) -> U
  same(x, x)
end
```

Replace the last expression with `same(x, 1_i32)`. Even if the only call
is `relay(7_i32)`, the second operand conflicts with rigid `U`. Renaming
`U` to `T` changes neither outcome. Passing a second independent `V` in
place of the literal fails even if both concrete arguments have equal types.

1. **Declaration.** Before native demand traversal, check every direct
   public `.adm` root definition with explicit type binders in the
   selected graph, including uncalled definitions. Report a signature
   outside the scalar profile as unsupported. Syntax and the G3 matcher
   can still inspect composite binders. Map each scalar parameter to its
   declaration and formal ordinal. A single expression may project a
   parameter or compose direct parenthesized scalar generic calls. Check
   operand expressions in authored order. A `Bool` or checked `Int32`
   literal has a concrete type. Reuse scalar lowering's integer payload
   check, including range and suffix. No operand can borrow type evidence
   from the consumer.
2. **Call.** Query the exact nested site under its enclosing declaration.
   Require a unique eligible generic candidate. Use a fresh application of
   the existing formal matcher and project the callee result through its
   ordered bindings. Compare the final symbolic type to the declared
   result. Preserve the first conflicting operand span. Unsupported lookup,
   ambiguity or exhausted budgets block completion. A valid symbolic edge
   still needs a checked callee body, concrete selection and macro admission.
3. **Instance.** The same source site in `relay(Bool)` and `relay(Int32)`
   has two concrete argument vectors but one selected declaration.
   Distinguish the enclosing instances. Reject conflicting demands in
   one instance. Reconcile the selected target against the symbolic edge,
   check the concrete result, and keep recursion and depth guards in force.
   Repeat the source check at graph publication. The cold body checker
   keeps unresolved calls pending. No symbolic result authorizes code.
4. **Reuse.** Cache the check by declaration within one captured selection
   session. Publication independently reconstructs the source evidence. The
   concrete memo remains local to that graph. Neither a name, an ordinal
   alone nor a prior snapshot can establish identity. A callee edit with
   the same signature must still recheck the callee before publication.

### Review and limits

* **Scope.** A formal from a different declaration in the same snapshot
  is out of scope even when its name and ordinal agree. Derive actuals
  from the authored expressions. Keep the Crystal `forall` path distinct.
  The candidate catalog supplies possibilities only. A successful
  application records the selected declaration and the inner substitution
  for the subsequent concrete checks.
* **Progress.** One fresh binding map per application suffices because
  each result projects a rigid input or a known primitive. No growing
  type terms can be built. Reject a self call immediately and inspect
  the symbolic edges with an iterative depth-first walk before demanding
  instances. Reject an edge into the active path even in an uncalled
  component. A second edge to a completed callee is valid. Expression
  nesting and active concrete demands each have a separate limit of 64.
  Revisit distinct instance budgets, fresh variables and the occurs check
  before admitting open recursive applications.
* **Evidence.** The cold checker records a pending request per inner call
  in operand-first order, with its symbolic match and enclosing instance.
  A successful declaration check alone says nothing about executable
  macro disposition, primitive authority or callee completion.
  Unused bodies get the symbolic check only. No general module or
  whole-program validation is implied.
* **Counterexamples.** Remove all calls to the invalid `relay`, swap
  `same` operands, introduce a second independent formal, reorder two
  binders at the call, substitute a wrong callee body without changing
  its signature, or introduce a competing declaration. The first invalid
  operand must remain visible and an invalid demand must publish nothing.
  [Native cases](../spec/native/adamas_generic_scalar_spec.cr) and
  [HIR checks](../spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr)
  exercise these boundaries.

The [language design](ADAMAS_LANGUAGE_DESIGN_SDD.md#construct-decisions)
prefers `def relay(x : type U) : U` and `Array(T)`. The executable generic
grammar for explicit binders still requires `-> U`. The parser accepts
both Array input spellings and records their formals.
Qualify the preferred result syntax separately, with callback arrows and
non-generic signatures as controls. Keep the explicit binder unambiguous.

## G4b. Contextual literals

**Implemented scope.** The [local matcher](../src/adamas_v2/semantic/project_hir/project_hir_type_unifier.cr)
checks one explicit generic declaration and one positional call in an
isolated `.adm` root. It reads literal evidence from the captured call.
A fact about an unfinished expression can arrive later. A contextual `[]` has no independent type
and must never be encoded as an unknown element type inside a closed key.
Keep authored evaluation order independent from constraint order.

1. Authenticate the call, declaration, every supplied fact and the
   syntax of each literal. An annotation, a Boolean or an explicitly
   typed integer supplies independent evidence. A nonempty array can
   synthesize its element type from independent homogeneous elements.
   Keep `[]` and unsuffixed numbers deferred. A missing nonliteral
   fact keeps the call pending even when a result type is available.
2. Solve invariant input equalities before bare inputs. Only a declared
   invariant result such as `-> Array(T)` may fill an open binding from
   a matching expected application. A bare `-> T` imposes an
   assignability check only. A solved input cannot be widened by either.
3. Default remaining unsuffixed integers to `Int32`. Check literals
   against the resulting substitution, including nested elements, widths
   and ranges. If no type fixes `[]`, ask for an annotation at the empty
   literal. Return the checked argument types to this candidate alone.

The [literal checker](../src/adamas_v2/semantic/project_hir/project_hir_contextual_literal.cr)
handles Boolean values, signed decimal and hexadecimal integers, explicit
`_i32` and `_u8` widths, adjacent `[]` and recursively literal arrays
with or without `of Type`. The local type depth limit is eight. Other
numeric widths, floating point and nonliteral elements inside a literal
array stay outside this slice. Typed nonliteral arguments still enter as
individual source-owned facts. A contextual result cannot be resubmitted
as an independent type for `[]` or an unsuffixed integer.

| Call and context | Local decision |
| --- | --- |
| `same([], [1])` or `same([1], [])` | `T = Array(Int32)` after defaulting. |
| `same([1], [] of UInt8)` | Check `1` as `UInt8`. No intermediate `Int32` array. |
| `same([], [])` with a bare `-> T` and expected `Array(UInt8)` | Ask for an element annotation at the first `[]`. |
| `push([], 1)` with inputs `Array(T), T`, result `Array(T)` and expected `Array(UInt8)` | Bind `T = UInt8` before defaulting. Replacing `1` with `300` fails at the number. |
| Same context with `push([], 1_i32)` | Report `Array(Int32)` against `Array(UInt8)` and retain the explicit input witness. |
| `same(1, x)` and `same(x, 1)` in a scalar body with rigid `x : U` | Both fail at `1`. An explicit `1_i32` remains an independent witness. |

**Coverage and publication.** A declaration-scope call appears as an
unexpanded hook in the raw inventory. The candidate-local view can
account for those records only when every one denotes a direct,
parenthesized, block-free root call of the candidate's name in the
same capture. A sibling hook, conditional declaration or macro keeps the
environment incomplete. This view never changes raw coverage, selects an
overload, authenticates macros or authorizes an instance. The independent
scalar-fact path still works without a complete nominal environment.

The [product diagnostic](../src/adamas_v2/native/project_native_call_graph_builder.cr)
can refine a type or syntax refusal for one direct root call after
the scalar body, macro and single-candidate checks. A solved `Array` or
`UInt8` binding is reported as outside native scalar generics. Neither
the HIR result nor this diagnostic supplies container lowering, an
ownership rule or an allocation proof. Composite signatures remain
unsupported by the scalar graph, even when unused.

A contradictory array retains its offending element even beside an open
`[]`. If an expected result lacks a required Array layer, the diagnostic
records the required depth and expected type. An unsolved leaf has no
actual type or binding witness to report.

The [regressions](../spec/semantic/adamas_generic_constraints_spec.cr)
compare 400 ordered pairs against explicit admissible type sets, replay
late facts in both orders, and attack fabricated facts, stale captures,
shadowed names and depth exhaustion. The [native checks](../spec/native/adamas_generic_scalar_spec.cr)
verify exact byte ranges and absence of artifacts on refusal. Repeat
after changes to source metadata, hooks, literal payloads, binding order,
primitive authority or macro selection.

## G4c. Contextual callbacks

The experimental `.adm` parser accepts one inferred parameter in
`->(v) { v > 0 }`. Its parameter node owns the exact name and has no
type child. The Crystal profile still requires typed parameters.
[Local HIR](../src/adamas_v2/semantic/project_hir/project_hir_contextual_callback.cr)
can check this direct argument of an explicit generic function in a single
captured root. The example illustrates that check.

```crystal
def apply(x : type T, fn : T -> type R) -> R
  fn.call(x)
end

def examine(n : Int32) : Bool no alloc
  apply(1, ->(v) { v > n })
end
```

The input defaults to `Int32`. The comparison reads the caller's scalar
parameter `n` and yields `Bool`, which fixes `R`. The caller's declared
result is unnecessary for that deduction. This is a local applicability
and effects check. Native execution of generic callbacks remains open.

### Evidence and order

1. Authenticate the call, declaration and arguments together. A supplied
   type for a Proc cannot replace checking its source. Missing ordinary
   facts keep the candidate pending. Each callback restriction has one
   bare input formal and one bare output formal. An explicit callback
   parameter fixes an exact input type. Even when an ordinary `Dog`
   can pass as an `Animal`, a callback accepting only `Dog` cannot take
   the place of one required to accept `Animal`.
2. Drain ready bodies before defaulting upstream literals. Each pass
   removes a callback or resolves one missing input. A result can feed
   another input, including when the consumer precedes the producer in
   the argument list. A chain `A -> B -> A` can start from a numeric
   argument or an invariant expected result. An unanchored cycle needs
   an annotation. At most 32 callbacks enter one candidate. Budget
   exhaustion or an unsupported expression leaves the candidate unknown.
3. Synthesize from the actual parameter, a checked capture, a G4b literal,
   a one-element array containing a checked read, or one supported
   primitive operation. The latter accepts two `Int32` atoms and one of
   `+`, `-`, `*`, `<`, `>`, `<=`, `>=`, `==`, `!=`. A deferred result literal
   still needs G4b checking. A bare expected result cannot type its own
   producer. An invariant result wrapper can constrain a free leaf.
   In `apply(1, ->(v) { 1_u8 }, 300)` with an additional `other : R`,
   the independent byte result forces a range error at `300`.
4. Keep the actual Proc, parameter, body result, input and output types,
   invocation, capture reads and declarations, and relevant effect sites
   on this application. Recheck each site even when its type substitution
   matches another call. No closure layout or runtime reuse follows.

### Lifetime and effects

The callee must have one expression. Walk a direct chain such as
`g.call(f.call(x))` from the declared result to an ordinary parameter,
checking declaration-owned formal ordinals at each edge. Every callback
must appear exactly once as a receiver. A repeated call, a stored or
returned callback, a bare `f(x)`, a helper or a branch fails this check.
A declared Array result may wrap the chain in matching singleton arrays.
This establishes synchronous use within the calling frame.

A callback parameter shadows an outer name. Additional reads must resolve
to typed primitive parameters of the immediately enclosing root callable.
The invocation must be its only direct statement. This excludes a prior
reassignment, an intervening block or Proc, and captures of borrowed or
owned storage. General liveness, mutation and escaping closures need
separate rules.

Under an enclosing `no alloc` contract, an array in the callback, an
ordinary array argument or a result wrapper fails with both the allocation
site and contract. A type fact for `read()` alone cannot certify its effects.
An ordinary name must match a typed scalar parameter in the same frame
and agree with its declaration. Only primitive inputs, direct scalar
reads and scalar literals qualify on this path. Unsupported calls, nested closures and unproved copy or drop
effects cannot establish the contract. No allocator, escape or code
generation fact is exported to a backend.

The [HIR cases](../spec/semantic/adamas_generic_callback_spec.cr) exercise
both pipeline orders, pending facts, exact equality, cyclic dependencies,
shadowing, reassignments, repeated calls and effect isolation. For a
single direct root call following its definition, the
[native diagnostic](../spec/native/adamas_generic_scalar_spec.cr) can
distinguish the inferred signature from an invalid argument after macro
and single-candidate checks. Both paths refuse publication. Recheck these
cases on changes to Proc ownership, source identity, formal binding,
primitive operations, effects, macro disposition or native selection.

## G4d. Named constraints

A public root generic can state which operations its body needs. The
first profile uses existing abstract classes for the contract and the
parent written on the concrete class for the conformance declaration.

```text
abstract class Selectable
  abstract def pick(other : self) : self
end

class Meter < Selectable
  def pick(other : Meter) : Meter
    other
  end
end

def choose(a : type T, b : T) -> T
  where T is Selectable
  a.pick(b)
end
```

For two inputs of type `Meter`, the local result is `Meter`. The call
retains the abstract `Selectable.pick` declaration and the separate
`Meter.pick` implementation. Removing `< Selectable` makes the same
method insufficient. A class with a matching method under another
contract also fails. Lowercase `self` in the contract means the exact
implementing type for this check. Both `self` and the resolved owner
type are legal inside the implementation. There is no inherited
conformance or call through an abstract receiver in this profile.
If `Kilo < Meter` is present, a value typed as `Meter` could dispatch to
an override. Static selection for `Meter` stays unknown with a reference
to the subclass. Other leaf classes can still supply evidence.

### Where a requirement gets its authority

1. **Signature.** One `where T is Name` follows the result on the same
   or next line in an experimental `.adm` definition. Its two source
   paths belong to the signature. The left path denotes an existing
   formal ordinal. The right path must resolve to a unique, public,
   non-generic abstract root class in the same snapshot. The local
   checker takes bare formal inputs and a bare formal result.
2. **Contract.** A direct abstract instance method contributes one
   unique name, zero or one positional input and a required result.
   The supported types are `self`, `Bool` and `Int32`. The local type
   view accounts for declaration-only abstract methods directly inside
   abstract root classes. It validates other such classes' requirement
   headers before using the local view. The global inventory stays
   partial. Macro hooks, includes and unrelated root calls still block
   this view.
3. **Body.** [Declaration checking](../src/adamas_v2/semantic/project_hir/project_hir_named_constraint.cr)
   takes an index and a declaration without any caller types. Check the
   parameters, member arguments, Boolean conditions, both branches and
   the result under rigid formals. An ordinary unary predicate such as
   `report(a)` requires one checked root `report(Selectable) : Bool`.
   A narrower `report(Meter)` cannot accept the rigid formal. Adding it
   before or after `choose` leaves the selected declaration unchanged.
   A resolved, unrelated parameter type is also inapplicable. This
   declaration-time selection deliberately differs from re-running
   overload resolution with each concrete type.
   An extra `a.secret(b)` fails even in an unused function or a branch
   that no current consumer takes.
4. **Implementation.** For each concrete direct root claim, check every
   requirement, including unused ones. Resolve the exact owner and its
   single contribution before substituting `self`. Check the complete
   instance signature and a supported expression body. Private or
   class methods, conflicting overloads, missing members and unchecked
   bodies cannot serve as implementations. Reopening a class cannot
   install a second implementation. A multi-unit program is outside
   this closed view, including a second module supplying the same pair.
5. **Call.** Missing facts stay pending. Resolve equality conflicts before
   asking for a conformance. Look up the solved type by snapshot and slot
   identity in the checked owner set. Only a selected contract operation
   receives an implementation. Report a missing conformance against
   both the argument and the clause. Evidence is specific to this source
   snapshot and candidate. Recompute after any change to the contract,
   owner, overload set, body, visibility or source closure.

The checker supports up to 32 requirements per contract, 64 direct
implementing owners and 32 levels of generic expressions. Exceeding a
budget leaves the obligation unresolved. An Int32 argument admits an
in-range integer literal or an explicit Int32, never a narrowed Int64. The
[member checker](../src/adamas_v2/semantic/project_hir/project_hir_contract_members.cr)
accepts a small expression subset including parameter reads and scalar
literals. This establishes type and implementation compatibility.
It cannot establish algebraic laws such as transitivity, nor does it
grant a copy, borrow, drop, allocation or ABI proof. A `self` result
has unknown ownership. A `no alloc` or `no raise` caller retains an
unresolved obligation at its effect marker. Native compilation
refuses the clause before publication. It can diagnose a bad declaration
even without a consumer. Virtual dispatch, other effect contracts,
multiple bounds, generic containers and separate-module conformance
need their own evidence.

Run the [G4d checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g4d-verification)
after changes to syntax ownership, nominal coverage, method checking,
candidate matching or native route selection.

## G5. Private declaration inference

```text
private def identity(value)
  value
end

if identity(true)
  identity(73_i32)
else
  identity(0_i32)
end
```

Here the declaration has signature `T -> T`. The program demands two
instances. Both integer calls use the same one. The graph returns 73.

The declaration test runs before call matching, including for an unused
function. In one experimental source unit, inspect only an immediately
`private` root method with one ordinary untyped positional parameter.
A single read of that parameter, optionally inside a final `return`,
introduces one rigid formal. Its key is the declaration reference and
ordinal zero. Retain the source handles for the parameter, body and read.
No lexical type named `T` is required. Explicitly typed parameters keep
their existing meaning.

Changing the set or order of callers must preserve the normalized formal
positions, restrictions and result. Each use gets fresh solver state.
A missing capability, a constant, a reassignment or a recursive call in
the body requires a signature at the declaration even with no consumers.
A failed argument or expected result can reject that use only. Keep
private visibility local to the exact source unit.

The [declaration pass](../src/adamas_v2/semantic/project_hir/project_hir_private_generic_signature.cr)
stores its result in the callable index for one source snapshot. It reads
the signature and body under the direct root visibility modifier. It
accepts the parameter read `value` and rejects `value()`, even if a
function of that name would return an appropriate value. It leaves the
original syntax and inventory unchanged. The formal has no lexical
spelling, so a class called `T` can be a concrete argument.

The [local matcher](../src/adamas_v2/semantic/project_hir/project_hir_type_unifier.cr)
uses the G1–G4 type rules for the inferred formal. A checked nominal
argument keeps its identity. `identity([true])` determines `Array(Bool)`
and `identity([])` still needs an element type. These judgments do not
authorize copying, ownership transfer, escaping borrows or allocation
effects.

The native path supports an isolated experimental `.adm` scalar graph with
`Int32` and `Bool` demands. An explicitly generic caller may pass its
rigid argument through the private callee. Selection still requires one
candidate, unshadowed primitives, macro admission and reconciliation.
Publication rederives the proof from the sealed source and requires a
read of the original parameter with the same concrete result type.
Other representations, imports, C exports, scheduled programs and
effect-bearing callers cannot use this native path. No inference is
added to Crystal, public APIs, owner methods or calls in the body of
the private function.

Re-run [G5 verification](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g5-verification)
when changing declaration ownership, literal typing, scalar lowering or
publication. A changed source snapshot requires a fresh proof.

## G6a. StaticArray specializations

A static array has two ordered arguments. The first is a type. The second
is a positive constant with an exact `Int32` value. In type annotations
`T[3]` and `StaticArray(T, 0x3)` describe the same specialization. An
element substitution or a different extent changes its identity even
when both representations occupy the same number of words.

```text
struct Batch(T, N)
  getter values : StaticArray(T, N)

  def initialize(@values : StaticArray(T, N))
  end
end

batch = Batch(Int32, 3).new(StaticArray(Int32, 3).new(7))
```

### What each check establishes

* **Local HIR.** A concrete array key preserves the exact element and the
  numeric extent. Validation recurses into the element in the current
  source context. A G5 identity call can preserve that key. The key
  grants no storage, copying or ABI permission.
* **Scheduled declarations.** A direct array extent in a stored field
  binds the corresponding struct parameter as a constant before any
  specialization. This includes arrays nested inside field types.
  For `Envelope(N, T)` storing `Batch(T, N)`, the second parameter of
  `Batch` determines the role of the first parameter of `Envelope`.
  Propagate these roles backwards through stored fields once per
  declaration parameter, regardless of source order. A cycle alone
  supplies no length. A getter must agree with the stored field. Using
  a length as a type, a type as a length or an undeclared length fails.
  Callers and getters cannot introduce a constant parameter.
* **Layout.** Intern by the resolved element and normalized length in one
  captured program. Require a positive element width and check
  `N <= 64 // element_words` before multiplication or field expansion.
  Nested elements include their complete value layout. The limit applies
  to the entire containing value as well. Live locals share a 64-word
  frame and a fallible result reserves a word for its tag. A value
  that fits in isolation can still exceed either bound.
* **Ownership and lifetime.** An initialized array evaluates its fill once
  and copies a complete value. Replacing the source leaves a spawned
  worker or buffered message unchanged. Task and channel handles are
  scoped references. Their presence propagates through nested fields,
  variants and unions. Reject escape through worker results, exported
  value types and outer bindings. Check the destination group before
  publishing a handle-bearing message. Descriptors, slice loans, owned
  buffers, read cursors and uninitialized storage have no array copy
  rule. Admitted elements require no per-element drop.
* **Target ABI.** The [scheduler](ADAMAS_SCHEDULER_CHANNELS_SDD.md)
  represents each value in aligned 32-bit words. A `UInt8` occupies
  one word and a `UInt64` occupies two. The generated C checks the
  type, extent and alignment of task locals, messages and the pool.
  It checks element stride, total bytes and alignment for each array
  layout on the target. These compile-time assertions add no runtime
  allocation. `.size` returns the element count. Constant projection
  and checked indexing of settlement rows use the same stride.
  The [layout contexts](LAYOUT_ABI_SDD.md#layout-contexts-and-one-authority)
  for a packed byte buffer and an external C signature remain separate.

Rebuild on a new capture, including an unchanged consumer with a
changed imported alias. Revalidate after a change to the target, runtime
carriers, ownership classification or lowering. The
[verification probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6a-verification)
exercise these boundaries. Public array parameters and results in C,
arbitrary constant expressions and native execution of general HIR
aggregate functions remain outside this slice.

## G6b. Exported generic value structs

A scheduled Adamas module can export an explicitly parameterized value
struct. The type and length arguments are supplied at each use. This
three-file example returns 42. The two imports of `types` name one
declaration, and the two spellings of the extent have one value.

```crystal
# types.adm
export struct Batch(T, N)
  getter values : T[N]
  def initialize(@values : StaticArray(T, N))
  end
end

# worker.adm
import "./types"
export def doubled(row : Batch(Int32, 2)) : Int32 no alloc
  row.values[0] + row.values[1]
end

# main.adm
import "./types"
import "./worker"
doubled(Batch(Int32, 0x2).new(StaticArray(Int32, 2).new(21)))
```

### What the compiler checks

1. **Declaration identity.** The [project index](PROJECT_NOMINAL_SDD.md#adamas-module-registration)
   registers each file's declarations separately. The [module resolver](../src/adamas_v2/native/scheduler/module_types.cr)
   grants access only through a direct import of an exported name.
   Equal names, equal widths and identical headers in disjoint files
   do not imply type equality. Two visible definitions of one name are
   ambiguous. An exported alias can give a concrete application a new
   spelling and retains its identity.
2. **Open interface.** Bind type and extent positions across the complete
   graph of stored fields before checking exported templates. For example,
   a field `Batch(T, N)` in `Envelope(N, T)` makes the first parameter of
   `Envelope` a length. Binders shadow same-spelled file declarations.
   Check free names in the defining file, including getters. Reject private
   dependencies, unavailable storage types, task and channel handles,
   malformed arity and invalid literal lengths even without a caller.
   The direct visibility rule for functions also applies to fixed names
   in exported struct getters, including concrete structs. A getter returning `T` needs
   no import of a same-spelled declaration.
3. **Concrete demand.** Resolve each actual in the caller's scope. A
   caller-private value is legal there and cannot occur in a public
   signature. Intern the declaring identity and the ordered, normalized
   type and length arguments within one captured program. Check every
   type argument, even one absent from storage. The [layout builder](../src/adamas_v2/native/scheduler/payloads.cr)
   substitutes into the original declaration, checks getters against
   fields, and verifies the complete substituted layout before publishing
   it. Actual widths, recursive layout and concrete getter agreement are
   checked on demand. An unused template has no concrete ABI.
4. **Ownership and effects.** Only self-contained values cross this
   boundary. A tuple, alias, array, variant or nested record cannot hide
   a scoped handle, buffer owner or borrowed view. Private wrappers remain
   subject to the scheduler's group checks. The empty field initializer,
   field-only getters, frame and tag limits, typed failure paths and G6a
   word representation still apply. Imported calls participate in the
   whole-run `no alloc` proof through generated IR and the target object.
   A heap estimate of zero alone cannot establish that proof.

A fresh capture recomputes visibility, parameter roles and layouts, even
if only the dependency changed. A discovery ordinal is local to its
capture. No template instance or proof is reusable across captures.
Refresh the [G6b probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6b-verification)
after changes to source ownership, substitution, carriers, target or
effect analysis. This scope covers scheduled `.adm` values, including
worker inputs and results. Generic function exports, separate compilation,
a public C aggregate ABI and noncopyable module exports remain open.

## G6c. Move-only generic structs

This section describes the initial one-owner profile. [G6d](#g6d-multiple-owners-and-field-moves)
supersedes its field-count and extraction restrictions.
[G6e](#g6e-inferred-loan-ends) refines the lifetime of named loans.
[G6f](#g6f-conditional-moves-and-drop-at-joins) extends the original
same-block restriction to conditional arms.
[G6g](#g6g-ownership-across-loops-and-scopes) extends the check to loops
and nested task scopes. [G6h](#g6h-reinitializing-a-moved-field)
permits initialization of a vacant leaf.
[G6i](#g6i-reinitializing-an-owning-subtree) extends initialization to
a nested owning structure.
[G6j](#g6j-reinitializing-a-local-owning-structure) extends it to the
owning local itself.

A specialization can own one built-in `ByteBuffer` in an allocating,
single-file hosted program. The following fragment runs in the successful
arm of `match ByteBuffer.new(n)` with `ok(bytes)`. The same template
also admits ordinary copies of `Packet(Int32)`.

```text
struct Packet(T)
  getter payload : T
  getter bias : Int32
  def initialize(@payload : T, @bias : Int32)
  end
end

# In the ok(bytes) arm
p = Packet(ByteBuffer).new(bytes.move, 10)
outer = Packet(Packet(ByteBuffer)).new(p.move, 3)
tally = 0
if n > 0
  loan = outer.borrow
  view = loan.payload.payload.slice
  tally = loan.bias + loan.payload.bias + loan.payload.payload.capacity + view.size
end
last = outer.move
last.release
tally
```

**Specialization.** The [layout builder](../src/adamas_v2/native/scheduler/payloads.cr)
recognizes the built-in type only in an owning constructor or worker
parameter. Check the ordered actuals and the substituted fields before
interning the instance. Exactly one actual and one stored field must
carry ownership at each level. Reject a phantom owner, a duplicated
owner, stored handles and getters named `move`, `borrow` or `release`.
The existing empty field initializer and typed field readers still apply.
A wrapper occupies the ordinary frame words for its metadata and one
zero marker for the buffer. Only the task's cleanup slot holds a pointer.
No wrapper allocation or user-defined drop runs.

**Lifetime.** A binding is usable in its own task while its name is
live. A [loan](../src/adamas_v2/native/scheduler/owned_buffer.cr)
is a read-only alias to the same frame slots. The owner remains readable.
A getter may copy ordinary data or project through another owning field
to read bytes, capacity, size or a slice. Extracting the owned field,
mutating through it, returning or capturing the wrapper or loan, and
hiding either in a copyable value are errors. Keep slice arguments
borrowed while their bounds and sibling arguments execute. Block moves
and releases until the last enclosing loan ends, including across an
`await`. A move or release must occur in the block that owns the binding.
Conditional consumption followed by a control-flow merge is outside G6c.

| Transition | Owner and cleanup obligation |
| --- | --- |
| Successful allocation or owned read | Bind the result in the successful arm or after `try`. A failed allocation creates no object to free. |
| Local move | Require a fresh binding and retire the old name. The same task keeps the resource. |
| [Construction or worker arguments](../src/adamas_v2/native/scheduler/owned_struct.cr) | Evaluate left to right. A move retires its source immediately and leaves the cleanup slot reserved without a name. A later suspension, failure, trap or cancellation cannot expose or overwrite the owner. |
| Completed construction | Bind the checked specialization only after the last argument succeeds. A local move or wrapper does not increment the heap transfer count. |
| [Worker handoff](../src/adamas_v2/native/scheduler/expressions.cr) | Require the exact specialization and pass every metadata word. Only successful task admission can move the backing store. Failed admission leaves the parent responsible. |
| Explicit release, normal block exit, `next`, `break` or `scope.cancel` | Release the resource if the exit leaves its region. An inner exit preserves an outer owner. |
| Task success, typed failure, trap or cancellation | [Task cleanup](../src/adamas_v2/native/scheduler/runtime.c) clears the slot before freeing the remaining allocation. An empty or transferred slot has no drop. |

**Proof boundary.** The heap report retains the original capacity while
a move is pending, including any overlap with a child launched by a later
argument. An owning specialization requires the allocating profile.
An invocation-wide `no alloc` contract rejects it. G6b module exports
remain self-contained. Channels, worker results, aliases, static arrays,
tuples, unions and synchronous helpers cannot transport an owner. A
synchronous helper can receive a checked byte slice. General destructors
and owning module exports remain open.

Recompute the specialization and its loan checks on every capture.
Rerun the [G6c probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6c-verification)
after edits to type substitution, argument order, frame layout, lifetime
regions, task admission, heap analysis or runtime cleanup.

## G6d. Multiple owners and field moves

An allocating, single-file hosted task can keep several independent
`ByteBuffer` values. The G6c one-leaf restriction is lifted. Each
owning type parameter must occur in storage. Two fields of the same
type require two distinct live sources. Repeating a type parameter
does not license a copy.

```text
struct Pair(T)
  getter left : T
  getter right : T
  def initialize(@left : T, @right : T)
  end
end

# Inside a worker with fails AllocationError
a = try "AB".encode
b = try "CD".encode
p = Pair(ByteBuffer).new(b.move, a.move)
view = p.right.slice
part = p.left.move
part.release
view[0] * 100 + p.right[1]  # 6566
```

**Reads and loans.** Prefer ordinary reads. The compiler infers the
backing store for `p.left.size`, `p.left[i]`, `p.left.slice` and byte
views passed to synchronous helpers. A named read-only alias such as
`loan = p.borrow` explicitly borrows a complete struct or subtree.
Ordinary reads and calls with a view need no such alias.
`q = p` remains an error for an owner. A named slice protects its
specific leaf [through its last use](#g6e-inferred-loan-ends).
An unnamed slice protects it through its consumer, including later
arguments and bounds. Moving another leaf
is legal. Mutation through a projected getter is excluded. A writable
destination must first be moved to a local. A view of a sibling can
stay live across fresh allocations and writes to that local. Replacing
the borrowed bytes themselves remains illegal.

**Identity and state.** The [layout](../src/adamas_v2/native/scheduler/payloads.cr)
enumerates owning leaves by flattened word offset. The compiler resolves
each [projection](../src/adamas_v2/native/scheduler/owned_struct.cr) to
a binding and offset, even through nested wrappers or two getters of
one field. A [live region](../src/adamas_v2/native/scheduler/owned_buffer.cr)
maps that place to a stable task-local slot. Slice provenance survives
helper calls, nested views, iteration and suspension without extending
the two-word slice representation. The runtime selects the corresponding
pointer, capacity, filled length and limit at each operation. The pool
and owned storage remain mutually exclusive within a task.

| Operation | Checked transition |
| --- | --- |
| `x = p.left.move` | Retire the selected subtree and bind the payload under a fresh local. [G6h](#g6h-reinitializing-a-moved-field) reserves the original slot for a refillable leaf. Leave disjoint siblings usable. |
| `p.left.release` | End the selected obligations. A dead field stays dead even if a new allocation reuses its slot. |
| `p.move` or `p.borrow` | Require every leaf of the selected value to be live. A whole move also requires all of them to be free of loans. |
| `p.release` after a partial move | Drop just the remaining leaves in reverse initialization order. A subtree with no live leaves is inaccessible. |
| Worker handoff | One owning formal can receive a whole specialization or a matching field. After admission, validate all source slots before transferring the first pointer. Child slots follow field order. Other slots stay with the parent. |

**Partial construction.** Evaluate arguments left to right. Each
successful inline `try` allocation or moved field becomes a cleanup
obligation immediately. It has no accessible destination name until
the constructor succeeds. An input move takes effect before the next
argument, even when that argument suspends. A fresh allocation failure
adds no obligation. A later error, trap or cancellation drops initialized
leaves newest first. For example, allocate 11 then 17 bytes, construct
from the 17-byte owner first and the 11-byte owner second, then fail
in a third argument. The required frees are 11 then 17. Moving the first
field out to a fresh local after successful construction instead makes
17 the newest obligation. Selecting a buffer for a read never changes
the order. Lexical exits and task teardown both use this rule.

**Bounds and limits.** The program reserves the maximum simultaneous
slot count required by any task, up to 64. The singleton keeps its
existing task layout. For multiple slots the compiler also computes
the task, frame and pool bounds. The 65,536-byte static limit on
`ad_run` still applies. Pointers never enter copyable frame words.
`explain` charges live capacities while evaluating later arguments,
counts each transferred leaf at its launch site and retains the
parent's other capacities. Repeated launches are bounded by task
capacity times slots per task times the largest known request.
A [saved baseline](../src/adamas_v2/cli/explain_baseline.cr) uses
`memory.heap.owner_slots` to check the same bound. Single-slot reports
omit the field. Unknown capacities remain unknown. Multi-owner programs
have no automatic early-release suggestion. A wrapper adds no heap allocation,
but a built-in owning specialization still fails the invocation-wide
`no alloc` gate.

Use successive `try` bindings, inline `try` fields or an allocating
`match`. Its unguarded `ok(name)` arm receives a fresh slot scoped to
that arm. On error the failed acquisition leaves earlier owners and
their views intact. [G6f](#g6f-conditional-moves-and-drop-at-joins)
extends consumption into conditional arms. Exported owners, user-defined
destructors and ownership in messages or results remain open.
Recompute the [G6d probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6d-verification)
when layouts, projection identity, operand order, heap accounting,
admission, suspension or cleanup change.

## G6e. Inferred loan ends

The scheduled compiler ends a named loan after the last statement
that can use it on the current path. No lifetime annotation or extra
`scope` is needed. A read infers the borrow. Use `.borrow` to name a
read-only alias of a struct and `.move` to transfer ownership.

```text
loan = p.borrow
view = loan.left.slice
right = p.right.move
n = inspect(view)
left = p.left.move
n + left.size + right.size
```

Here `loan` protects both fields until the slice is created. The slice
then protects just the left field through the call. Adding `view[0]`
after the second move rejects that move. A second slice, a subslice
or a reborrow creates its own obligation, even with the same backing
store. Releasing an owner and reusing its slot cannot revive an old view.

**How the check works.** The [loan analysis](../src/adamas_v2/native/scheduler/loan_liveness.cr)
maps each named loan to its set of owner slots, or to the task buffer
for a view without a slot. For each statement list with active loans,
it indexes uses in the sealed source tree. Before lowering a statement,
it retires names whose last use has passed. The whole consuming expression
stays protected through later arguments, checked bounds, helper calls,
typed error propagation and suspension. Anonymous consumers, external
inputs and iterator cursors keep separate pins. An unused loop item
cannot release the cursor's backing store.

The [statement lowering](../src/adamas_v2/native/scheduler/program.cr)
checks each branch with its own loan map and the names needed by the
continuation. A direct return or failure bypasses the continuation.
`next` goes back to the loop head, `break` reaches the loop exit and
`scope.cancel` reaches the enclosing scope's exit. Each listener arm
may run again. A view declared inside an iteration is fresh on each
pass. An outer loan used on a later pass stays live on the backedge.

[G6m](#g6m-last-uses-in-nested-loops) refines the treatment of nested
jumps and branches whose arms all transfer control.
[G6n](#g6n-loans-under-shadowing) handles lexical shadowing in arms
and parameterized blocks.
[G6o](#g6o-last-uses-across-task-scope-exits) checks whether the last
task scope in a list can reach the list's normal successor.
[G6p](#g6p-reachable-loan-uses) also checks which statements, arms
and jumps can execute before that successor.
[G6q](#g6q-known-local-values-in-loan-analysis) extends the same
analysis to known Boolean and integer locals.
[G6r](#g6r-branch-facts-in-loan-analysis) narrows their possible
values on each edge of a test.
[G6s](#g6s-relations-between-locals) also tracks their relative order.
[G6t](#g6t-stored-boolean-origins) follows a comparison through a saved flag.

**Boundaries.** This is structured control-flow analysis. Ambiguous
outcome tags and conditions that would require proving two predicates
exclusive may conservatively extend a loan. Ending a loan
emits no instruction and changes neither the ABI nor cleanup order.
The owner still drops on its original exit unless explicitly moved or
released. [G6f](#g6f-conditional-moves-and-drop-at-joins) checks which
moves reach a join. Escaping views and implicit owner copies remain
excluded. A task cannot take a slice even when its owner moves in the
same call. A synchronous helper can borrow slices but cannot take an
owner. An allocating owner still fails the invocation-wide `no alloc` check.

The [G6e probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6e-verification)
pair valid last reads with reachable conflicting uses. Revisit them when
adding a way to bind, store or capture a view, a new control-flow edge,
a suspension point or a change to heap advice or storage identity.

## G6f. Conditional moves and drop at joins

A scheduled `if`, `unless` or exhaustive `match` can consume an owner
or one of its fields in an arm. A missing `else` on a conditional leaves
the entry state intact on the untaken edge. The subject or test runs
once before the split. A failed pure guard proceeds to the next pattern
with the same incoming owners.

```text
n = 0
if send_left
  n = await consume(p.left.move)
else
  n = p.left.size
end
right = p.right.move
```

At a join, a leaf is usable only if every continuing path still owns it.
It needs cleanup if **any** continuing path still owns it. In this example
`p.right` remains usable, while a second use of `p.left` or a whole
`p.move` must fail. The parent keeps the left slot and its heap charge
until cleanup. Reuse is safe immediately when all continuing paths
consumed the leaf. A returning arm does not reach the next statement.
A move into an arm-local binding gives that binding the arm's lifetime.

The [branch join](../src/adamas_v2/native/scheduler/owner_branches.cr)
saves the ordered incoming owners and their heap capacities. Each arm
ends its local bindings before contributing to the join. Loop-local
`break` and `next`, `scope.cancel`, `return` and typed failure leave
the current statement list. An inner scope with a cancellation exit can
still reach its own successor. No equality of predicates is assumed.

Two compile-time masks cover the existing 64 task-local slots. Union
keeps possible cleanup obligations. Intersection includes only definite
owners, so nesting a join cannot restore a conditional leaf. Only a
definite leaf can be read, moved or released explicitly. A whole move
or borrow also requires every leaf. An untouched sibling can still be
read, borrowed or moved independently. An explicit aggregate release
can discard remaining definite fields after an unconditional move,
but cannot consume a conditional field.
[G6k](#g6k-whole-structure-initialization-after-conditional-moves)
allows a complete replacement to clean up conditional fields when every
continuing path has already given up at least one field.

`adamas explain` keeps a possible owner's capacity and slot at the join.
It retains allocation and launch events from every arm, so the bound
can overestimate mutually exclusive work. A conditional owner cannot
receive early-release advice. At lexical exits the existing
[guarded drop](../src/adamas_v2/native/scheduler/runtime.c) skips an empty
slot. Terminal cleanup follows the runtime's reverse registration order.
The join adds no runtime flag, allocation or change to the task ABI.
Allocating a buffer still fails the whole-invocation `no alloc` gate.

Recheck the [G6f probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6f-verification)
when storage identity, jumps, loan ends, task transfers, accounting or
cleanup changes. Test a second allocation after a one-sided move,
opposite arm order, nested exits, worker transfers, live loans and
ordered native frees. A slot reused while a possible owner remains,
a successful read through a conditional leaf or an extra free refutes
the implementation. [G6g](#g6g-ownership-across-loops-and-scopes)
extends this join to loop and task-scope exits.

## G6g. Ownership across loops and scopes

A scheduled task can move a buffer, one field or a complete owning
structure into a nested loop or `scope`. A local move keeps the slot
except for [refillable fields](#g6h-reinitializing-a-moved-field).
[Binding the destination](../src/adamas_v2/native/scheduler/owned_buffer.cr)
assigns cleanup to its block, innermost loop and task scope.
The source cannot be read again on that path. A worker handoff removes
the obligation from the parent. Existing last-use and capture checks
still apply.

```text
n = 0
while limit > 0
  scope do
    n = await consume(pair.left.move)
    break
  end
end
right = pair.right.move
```

Here the loop can skip the transfer. The left field is unavailable for
further reads but still needs a guarded drop. The right field remains
usable. Replacing `break` with `next` would repeat a move and is rejected.
A buffer allocated inside the loop can be moved afresh on each trip.

**Exit rules.** [Lowering](../src/adamas_v2/native/scheduler/program.cr)
records a jump before restoring the surrounding arm. Each
[join](../src/adamas_v2/native/scheduler/owner_branches.cr) applies
the same per-field access and cleanup masks as G6f.

* At a scope exit, join normal fallthrough with every reachable
  `scope.cancel` targeting that scope. Remove the locals being dropped
  before recording each edge. A cancellation before a move can preserve
  the old owner. A cancellation after a move cannot restore it.
* At a loop exit, join the incoming state (zero trips or exhaustion)
  with every `break` targeting the loop. Untouched fields stay usable.
  Reserve possibly live slots and capacity until guarded cleanup.
  For literal `while true` and `until false`, only breaks reach the
  successor. Literal `while false` and `until true` preserve the entry
  state. An unconditional jump excludes subsequent dead exits.
* Each `next` and implicit backedge must preserve the ordered entry
  owners after iteration locals drop. A consumed outer field can reach
  a break, return, failure or cancellation that leaves the loop.
  A break from an inner loop alone cannot justify an outer backedge.
  Check every handler independently, including `listen` and byte iteration.
* Keep loop tests, short-circuit right operands, descriptor transfers,
  escaping views and reassignment of a moved binding restricted.
  No general trip-count or predicate correlation is assumed.

Normal exits and jumps drop local owners in reverse registration order.
A jump through inner task scopes drops the leaving parent bindings before
aborting their children. This order relies on the prohibition of
child loans from parent-owned buffers. Revisit it before admitting
such loans. A terminal failure or cancellation uses the existing task
cleanup, including for a move whose next allocation failed.

**Before admitting user destructors or owners with borrowed fields,**
check cleanup across lexical depths. A field, subtree or local
replacement can register an outer field after an inner local. A jump
leaving both blocks then frees the new outer field first. Normal fallthrough leaves
the inner block first. The current independent buffers permit either
sequence. If an inner destructor can still use outer storage, unwind
inner blocks first, then use reverse registration order within each
block. Test the same replacement on fallthrough, jumps and task abort.

The compiler adds no runtime tracking field or extra allocation.
The allocating hosted profile and invocation-wide `no alloc` gate are
unchanged. Heap estimates can still include unreachable allocation events
and overestimate unjoined launches in a loop.

Run the [G6g probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6g-verification).
Refute this contract with a repeated move, a stale read after cancellation,
an underestimated heap bound, or a missing, duplicate or late free. Check
zero trips, nested loops and scopes, interruption before and after a move,
a worker handoff and a fresh allocation reusing a slot. Recheck on changes
to jumps, loan liveness, registration order, worker transfer or heap analysis.

## G6h. Reinitializing a moved field

A scheduled task can initialize a definitely empty `ByteBuffer` leaf
of a local owning structure with a fresh fallible allocation or an
explicit move. The existing assignment syntax names a stored leaf by
its binding and flattened offset. Two readers of the same field refer
to the same storage. No user setter runs.

```text
while i < limit
  previous = pair.left.move
  pair.left = try ByteBuffer.new(23)
  total += previous.capacity
  i += 1
end
```

The extracted owner and its replacement can coexist. To rotate two
fields without allocating, use `previous = pair.left.move`, then
`pair.left = pair.right.move` and `pair.right = previous.move`.
A fresh replacement can also use `try await feed.read_exactly(n)` in
a worker with the appropriate failure union.

**Access and control flow.** [Lowering](../src/adamas_v2/native/scheduler/owner_refill.cr)
accepts a stored leaf vacated by a direct move or release on **every**
continuing path. Reading a hole, overwriting a live or possibly live
field, writing through a loan and reviving a consumed aggregate are
errors. The previous owner's last use still governs extraction. A view
of a sibling or of the extracted local can remain live. A whole move or
loan requires all leaves again. [G6i](#g6i-reinitializing-an-owning-subtree) adds
whole subtree initialization. [G6j](#g6j-reinitializing-a-local-owning-structure)
permits a complete replacement of a moved local. Mutation of a live
projected buffer and user destructors remain outside this profile.

The [join](../src/adamas_v2/native/scheduler/owner_branches.cr) keeps
a vacancy only when all edges carry it. A missing obligation after
whole release conveys no permission to initialize. The new buffer
inherits the destination's block, loop and task scope. Every explicit
or implicit repeat must restore entry identities and occupancy after
iteration locals drop. In a `match ByteBuffer.new(n)`, the success arm
can move its binding into the field. A failure arm that breaks leaves
a hole at the exit. One that continues without restoring an initially
live field fails the repeat check. Zero trips, cancelled scopes and
terminal exits retain their G6g rules.

**Storage and failure.** Only fields targeted by a write reserve their
slots while vacant. Moving such a field to a local relocates its
descriptor to a spare slot. A worker takes the payload on admission.
A direct allocation can fill the reserved slot, and a move from another
owner rebinds its descriptor. Neither move copies bytes. Only the
immediate producer under `try` gets the destination. Only success
publishes a live field. Failure or cancellation cleans up the resources
actually acquired, including any partially read input. The
[runtime](../src/adamas_v2/native/scheduler/runtime.c) drops the
leaving subset in reverse registration order, which can differ across
paths at one release site. A vacant slot has no destructor.

The 64-slot and static frame bounds include reserved and temporary
slots. [Heap analysis](../src/adamas_v2/native/scheduler/heap_analysis.cr)
uses the largest reachable capacity of each refillable field, including
at the start of later iterations. Transfers between fields can form
cycles. Count a field once per search and return unknown for unresolved
sizes or more than 4,096 candidate edges. The independent maxima may
overestimate combinations that never coexist. This is still the
allocating hosted profile. An owning specialization is rejected by
the invocation-wide `no alloc` check.

Run the [G6h probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6h-verification)
after changes to projection lookup, ownership joins, destination passing,
worker admission, I/O cleanup or heap bounds. A stale read, a duplicate
or missing free, a drop in static field order when registration differs,
or an underestimated second iteration refutes the contract.

## G6i. Reinitializing an owning subtree

In the single-file hosted scheduler an owning field can be restored
after moving or releasing some or all of its buffers. The constructor
can reuse a surviving field. For an `Inner(T)` with fields `left : T`,
`tag : Int32` and `right : T`, this loop swaps the two buffers without
allocating a replacement payload.

```crystal
while i < limit
  old = wrap.item.left.move
  wrap.item = Inner(ByteBuffer).new(wrap.item.right.move, 8, old.move)
  i += 1
end
```

Alternatively, use `wrap.item = fresh.move` with a complete value of the
same specialization. Both forms restore the whole field, including its
scalar data. A previously extracted `old = wrap.item.move` keeps its
original tag even if an enclosing field is subsequently replaced. The
compiler copies the frame words of a reusable projection into the new
local. It transfers buffer descriptors without copying payload bytes.

**What a write requires.** Resolve the stored field under a local owner.
G6i requires a definite state for each covered buffer and at least one
vacancy. Reject a fully live destination, an unproved vacancy, an
outstanding loan of any survivor, a write through a loan, an incomplete
source or a different nominal specialization with the same layout.
A disjoint sibling can stay borrowed. The check precedes evaluation
of the replacement. G6j applies these checks to a local at depth zero.
G6k permits conditional owners at depth zero. [G6l](#g6l-conditional-restoration-of-nested-structures)
extends that proof to nested assignments.

The [field index](../src/adamas_v2/native/scheduler/owner_refill.cr)
reserves all buffer slots below each written field. Each vacancy
remembers the depth of the move or release. Moving a whole field
prevents a deeper write from reviving its stale metadata, even when
both projections start at the same offset. A release of a partially
moved field closes its earlier holes at the enclosing depth. At a
[join](../src/adamas_v2/native/scheduler/owner_branches.cr) keep the
shallowest possible loss, even for a conditional slot. A consumed root without
a whole local write has no remaining slots to initialize. A repeat must
restore the entry state of every outer slot, including vacancy depth.

**Order and interruption.** [Lowering](../src/adamas_v2/native/scheduler/owner_subtree.cr)
has three obligations.

1. Evaluate the operands in source order. Register each successfully
   acquired buffer in its own slot. A complete aggregate move updates
   all its registrations in one scheduler step. Cancellation cannot
   observe a prefix of that move.
2. After the last operand succeeds, determine which old fields still
   belong to the destination. An operand may have moved a survivor
   into the new value or handed it to an awaited worker. On failure
   or cancellation before installation, ordinary cleanup sees the
   registrations acquired so far, including the old survivors.
   Previous moves and worker handoffs are not undone.
3. In one scheduler step drop just the survivors in reverse runtime
   registration order, install the replacement descriptors in field
   order and publish the scalar words. The new fields inherit the
   destination's scope. The extracted owners and disjoint fields
   retain their own lifetimes. A subsequent exit drops each remaining
   registration once, newest first.

The 64 descriptor slots include reserved fields and staged operands.
The frame bound includes independent metadata. Heap accounting charges
both generations while they overlap and follows field transfers across
iterations. The G6h conservative bounds and `no alloc` restriction still
apply. Owning `ByteBuffer` values require an allocating invocation.

Run the [G6i probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6i-verification)
after changes to projection identity, joins, descriptor order, worker
admission, cancellation, frame reuse or heap analysis. Stale metadata,
a partial move visible during cancellation, a missing or repeated free,
a change to a disjoint owner or a peak below the live capacities refutes
the contract.

## G6j. Reinitializing a local owning structure

In a single-file hosted task, a local or an owning worker parameter
can receive a new, complete value of its original specialization.
For two independent `Pair(ByteBuffer)` locals, this exchanges the
structures without allocating new buffers or copying their payloads.

```crystal
tmp = p.move
p = q.move
q = tmp.move
```

A constructor can fill a partially moved local and consume a survivor.
For example, after `old = p.left.move`, the statement
`p = Pair(ByteBuffer).new(p.right.move, old.move)` exchanges its fields.
A constructor can also use fallible arguments, including a suspended
read. A bare `ByteBuffer` still requires a fresh local.

**Binding and lifetime.** The [write index](../src/adamas_v2/native/scheduler/owner_refill.cr)
looks for a later assignment within the declaring block of the same
task. A declaration in a sibling arm cannot reserve slots for this
local. A worker parameter exists on entry, so its first assignment
already counts. A syntactic write on a dead path can still reserve
storage. Reserve every leaf of a targeted local at depth zero.
A whole move or release vacates that depth. A write to a descendant
alone cannot revive the old metadata. Moving the whole value to another
local preserves its scalar words independently of later assignments.

The [assignment](../src/adamas_v2/native/scheduler/program.cr) keeps
the original frame location, block, loop and task scope, including
when the replacement runs inside a nested scope. Require a vacancy on
every continuing path. G6j handles definite field states. [G6k](#g6k-whole-structure-initialization-after-conditional-moves)
also handles different vacancies across paths.
Reject live overwrites (including `p = p.move`), incomplete sources,
captured destinations, writes through a loan and outstanding views of
surviving storage. An extracted value has its own lifetime. Its views
can remain live during replacement. Check the original outer ownership
state at each repeat, including `next`.

**Publication and cost.** Use the [G6i installation step](#g6i-reinitializing-an-owning-subtree).
A failure or cancellation before installation drops the registrations
actually held. A worker that already took the previous generation keeps
it. On success, drop old survivors in reverse registration order, then
publish all replacement descriptors and words in one scheduler step.
The 64 descriptor slots include vacancies, extracted owners and staged
operands. Frame limits include independent scalar snapshots. Heap
bounds include simultaneous generations and can widen across repeats.
No public ABI or `no alloc` rule changes. Owning buffers still require
an allocating invocation.

Run the [G6j probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6j-verification)
when changing local lookup, frame reuse, loan ends, control flow,
worker transfers, cleanup or heap accounting. A stale scalar, shared
payload, lost registration, premature drop at an inner scope exit or
underestimated peak invalidates the result.

## G6k. Whole structure initialization after conditional moves

In the hosted single-file profile, an `if` or `match` can extract
different buffers from an owning local or worker parameter. A single
assignment after the join can restore the complete structure.

```crystal
if take_left
  prior = p.left.move
else
  prior = p.right.move
end
p = Pair(ByteBuffer).new((try "XY".encode), (try "ST".encode))
p.left[0] * 100 + p.right[0]
```

Each arm drops its own `prior` on exit. The assignment drops the old
right buffer on the first path and the old left buffer on the second.
Both new fields are available immediately after publication. An exact
`fresh.move` can also supply the new value.

**Why a per-field check fails.** Contrast this with moving both fields
in one arm and neither in the other. Both examples leave two conditional
fields. The second has a path on which the old structure is intact.
Reject that assignment before evaluating any argument. Include the
implicit `else` and any zero-trip loop edge. A return or typed failure
does not reach the assignment. Use the existing exit targets for
`break` and `scope.cancel`.

**Join proof.** The [compiler](../src/adamas_v2/native/scheduler/owner_branches.cr)
groups reserved depth-zero slots by binding at entry. Their identity
survives a move. A consumed binding without those reservations cannot
supply a vacancy. For each root, record the following facts.

1. On a continuing edge, count the definitely vacant slots and add one
   if an earlier join proves a vacancy among its conditional slots.
   Count this inherited fact once, regardless of how many slots carry it.
2. Intersect the definitely vacant sets to obtain the common holes.
   If the smallest edge count exceeds the number of common holes,
   every path has a vacancy among the merged conditional slots. Store
   that fact on the conditional leaves in the ordinary ownership
   snapshot. A particular conditional leaf may still be live.
3. A definite leaf or subtree can be filled separately. Filling the
   last common hole removes the justification it supplied. A vacancy
   proved among conditional leaves survives a disjoint write. G6l
   invalidates overlapping proofs on a nested write. Whole publication
   clears both facts.
   A repeat must reproduce the entry snapshot, including this proof.

For example, if both arms release `left` and only one releases `right`,
filling `left` leaves one intact path. Another whole write is invalid.
If both arms release `spare` and each gives up a different nested leaf,
filling `spare` still leaves a vacancy on every path.

**Commit and limits.** [Stage the replacement](../src/adamas_v2/native/scheduler/owner_subtree.cr)
under the existing loan, specialization and 64-slot checks. A definitely
live sibling may move into the constructor. Recompute the targets after
staging. [Guarded cleanup](../src/adamas_v2/native/scheduler/runtime.c)
walks the actual registrations in reverse order and skips empty slots.
Drop survivors and publish all new descriptors and scalar words in one
dispatch. A failed allocation or cancelled read before that step leaves
cleanup responsible for the registered old and staged values.

A conditional field remains unavailable for reads, borrows, moves,
explicit release and individual initialization. G6l allows a whole
nested destination with its own proof. No predicate correlation,
new task state or runtime allocation is needed for the proof.
`adamas explain` charges possible survivors during staging,
even when mutually exclusive. Allocating calls still fail transitive
`no alloc` checking.

Run the [G6k probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6k-verification)
after changes to binding identity, ownership joins, descendant writes,
loan ends, repeat checks, cleanup or heap accounting. Revisit the proof
before permitting any separate write to a conditional field.

## G6l. Conditional restoration of nested structures

In the hosted single-file profile, a complete assignment can repair
a nested owning field after different branches consume different parts
of that field. A live view of an outside sibling remains valid.

```crystal
view = wrap.spare.slice
if take_left
  old = wrap.item.left.move
else
  old = wrap.item.right.move
end
wrap.item = Inner(ByteBuffer).new((try "XY".encode), 7, (try "ST".encode))
wrap.item.tag + view[0]
```

**Two checks before staging.** Every continuing path must have given up
at least one buffer inside `wrap.item`. Moving only `wrap.spare` on one
arm fails this test. Every ancestor must also remain available on every
path. A move of `wrap.item` itself permits complete replacement of that
field. A move of `wrap` blocks the same assignment, even if both places
have exactly the same offset and owning leaves. Restore the moved
ancestor as a whole first. Individual writes still require a definitely
vacant leaf. A conditional leaf cannot be used as a source.

**How the join distinguishes these cases.** For every reserved leaf the
[field index](../src/adamas_v2/native/scheduler/owner_refill.cr) walks its
stored layout once, recording each enclosing structure down from the
shallowest possible write. Group slots by binding, word offset and
depth at join entry. Aliased readers of one field have the same group.
A group can prove a vacancy only while all its slots remain represented.

* Keep the shallowest possible move or release depth on each slot,
  including conditional slots. A missing binding on any continuing edge
  blocks descendant writes through later joins too. A depth on a
  conditional slot never makes that slot definitely empty.
* Apply the [G6k count](#g6k-whole-structure-initialization-after-conditional-moves)
  separately to each group. An incoming conditional vacancy counts once
  only if the entire set of slots that proves it lies within the group.
  Exclude common holes from the resulting set. The result fits in the
  existing 64-slot domain regardless of nesting depth.
* Groups are nested or disjoint. Keep the smallest proven set containing
  each conditional slot. A proof inside a child also holds for its
  parent. The converse fails when the set crosses siblings. Store these
  masks and depths in the ordinary branch and loop snapshots.

**Publication.** [Check](../src/adamas_v2/native/scheduler/owner_subtree.cr)
the full destination and overlapping loans before staging. Check the
exact specialization while staging the operands in source order. A definite survivor may itself move into the
new value. Recompute the old survivors after staging, drop only their
active registrations in reverse order and publish the complete value in
one dispatch. Failure or cancellation during staging cleans up the
registered operands and old owners on the actual path.

Clear any vacancy proof that mentions a replaced slot, including a
proof carried by an untouched sibling. For example, one arm gives up
`item.left` and `spare`, the other only `item.right`. Replacing `item`
makes the second path intact, so another whole write to the parent
must fail. If both arms also gave up different leaves of an independent
sibling, that sibling's own proof still permits replacing the parent.
The compiler does not reconstruct correlations between later predicates.

All new facts live in the compiler. Runtime task layout, dispatch and
cleanup primitives stay unchanged. `adamas explain` still charges live
siblings, possible survivors and staged operands together. A constructor
that allocates a buffer still fails a transitive `no alloc` check.

Repeat the [G6l probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6l-verification)
when changing layout, slot identity, continuing edges, snapshot equality,
loan checks, publication, cleanup or heap accounting.

## G6m. Last uses in nested loops

A named loan can end before an inner loop even when that loop repeats.
In this [example](../spec/native/adamas_scheduler_loan_ends_spec.cr),
`p` owns two byte buffers and `loan` aliases the original pair.

```text
loan = p.borrow
n = 0
i = 0
while i < 2
  n = loan.left[0]
  p.left.release
  p.left = try "XY".encode
  j = 0
  until j == 2
    j += 1
    next
  end
  i += 1
  break
end
n * 100 + p.left[0]
```

For original bytes `"AB"` the result is 6588. The inner `next` only
repeats the counter loop. Change the outer `break` to `next` and the
release must fail at compile time. Restoring the owner in the same slot
does not make a loan of the old bytes valid again. Moving the declaration
of `loan` immediately before its read inside the outer loop creates a
fresh loan on each pass. That variant returns 8888 after two passes.

**Jump targets.** The [last-use index](../src/adamas_v2/native/scheduler/loan_liveness.cr)
treats a nested statement as one position in the enclosing list. It
visits the test or call header with the enclosing targets and indexes
every variable use in the body. A loop binds `break` and `next` in
its body. A task scope binds only `scope.cancel`. Thus cancellation
can cross loops, and loop control can cross task scopes. A listener
owns the jumps in all its handlers. The same loop rule applies to byte
and CSV field iteration and to `try await` record and fragment loops.

Reads on a local repeat already occur inside the indexed statement.
Reads on a local exit occur in its continuation. Neither jump needs
the target of an enclosing loop. When [lowering the body](../src/adamas_v2/native/scheduler/program.cr),
the compiler installs its own real targets and checks each branch
again. A loop head retains the incoming loans needed on a repeat,
including a later event in a different handler. Independent cursor
and helper pins remain in force.

**Fallthrough.** An `if`, `unless` or [exhaustive match](../src/adamas_v2/native/scheduler/patterns.cr)
at the end of a list has no normal successor if every arm ends in a
transfer. Each jump still contributes its own target and each return
or failure still consumes its operands. A missing `else` on an `if` or
one continuing arm keeps normal fallthrough. A guarded pattern cannot
establish exhaustive coverage by itself.

The compiler does not prove a loop executes or correlate separate
tests. These limits can retain a loan longer than needed. [G6o](#g6o-last-uses-across-task-scope-exits)
extends the exit rule to task scopes. The analysis changes
no runtime instructions, storage layout or drop order for existing
programs. Repeat the [G6m probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6m-verification)
when changing jump binding, block dispatch, match coverage, named
loans or storage reuse. In particular, revisit `each` before admitting
a receiver block that does not create a local loop.

## G6n. Loans under shadowing

A local binding can reuse the name of a borrowed view without keeping
the old bytes live. For a fixed buffer `dst` containing `"AB"`, this
[example](../spec/native/adamas_scheduler_loan_ends_spec.cr) returns
156 for `flag == 0` and 157 for `flag == 1`.

```text
view = dst.slice
n = view[flag]
match "Z".encode_into(dst)
when ok(view) then n += view + dst[0]
else n = -1
end
n
```

The slice's last use is the indexed read. The success arm binds the
number of bytes written, here 1. Adding `view[0]` after `end` makes the
refill illegal because the old slice is visible again. The same rule
protects a struct loan across release and reuse of an owner slot.

**Binding boundaries.** The [last-use pass](../src/adamas_v2/native/scheduler/loan_liveness.cr)
uses the [parser's pattern walk](../src/adamas_v2/frontend/case_parser.cr)
for nested enum fields and `ok(name)` or `error(name)` payloads.
A match evaluates its subject in the enclosing environment. Each arm
introduces bindings for its guard and body. If the guard fails, those
bindings go out of scope before the next arm. Block parameters hide a
name only in their body. Receivers, sources, loop tests and other header
arguments still see the enclosing bindings. This covers byte, record,
fragment and CSV iterators, `listen` handlers and `Task.then`. The
`message` in `on message do` is a selector even if a local has that
name. An ordinary `on(message)` call still reads its argument.

**Control flow.** When indexing a nested list, start with the bindings
already installed by [match lowering](../src/adamas_v2/native/scheduler/patterns.cr)
and [handlers](../src/adamas_v2/native/scheduler/program.cr). An inner
use cannot extend a hidden loan. A read after the block, at a loop
head, in another handler on the next delivery, or after cancellation
can still require the original storage. Keep the destination's live
names on normal exits, `break`, `next` and `scope.cancel` even when
hidden at the transfer. Independent aliases, anonymous consumers and
cursor pins retain their own obligations. Loans still require fresh
locals. Shadowing gives no permission to reassign, capture or return
a borrowed value.

**Ambiguous names.** A bare `ok`, `error` or `cancelled` may be a
tag without a binding. On an integer, boolean or ordinary enum it
binds a local. The scan recognizes those types on literals, enum
constructors and established, unshadowed locals, including parentheses.
An inner `on completed(work) do |flag|` hides an outer integer `flag`.
Matching the completion must still protect a slice named `ok` read
under `when ok`. The same rule applies to a stored `Task.all_settled`
row even when the task cannot fail. Its `ok` arm still tests a tag.

**Limits.** For an unknown subject such as a call, the scan conservatively
counts same-named reads under those three bare patterns. This can
extend a loan even if the call eventually resolves to a scalar.
After resolution the arm uses its actual bindings. There is no added
runtime state, ABI change or allocation. Repeat the
[G6n probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6n-verification)
when changing pattern syntax, outcome tags, parameter binding, jump
targets, the fresh-local rule or owner slot reuse.

## G6o. Last uses across task scope exits

A loop can refill a buffer after its last read even when the `return`
or `break` that prevents another iteration sits inside nested task
scopes. With `dst` holding `"AB"`, this [example](../spec/native/adamas_scheduler_loan_ends_spec.cr)
returns 66 for `flag == 0` and 155 for `flag == 1`.

```text
view = dst.slice
n = 0
while flag == 1
  n = view[0]
  match "Z".encode_into(dst)
  when ok(k) then n += dst[0]
  else n = -10
  end
  scope do
    scope do
      return n
    end
  end
end
view[1]
```

The zero-iteration path reads the original `B`. Only the returning
path writes `Z`. Replacing `return n` with `next` would read the
old view on another iteration. A `break` would reach `view[1]`.
Either change makes the write invalid.

**Exit rule.** The [last-use pass](../src/adamas_v2/native/scheduler/loan_liveness.cr)
omits a list's implicit successor for a final task scope if its body
ends in a transfer on every arm and no `scope.cancel` targets that
scope. The rule composes through nested scopes. It keeps the concrete
targets of `break` and `next`, including a listener's next delivery.
Each return and await still consumes its operands. A failing `try await`
propagates the typed error through the active scopes. Success continues
to the next statement. The [failure syntax](../src/adamas_v2/frontend/adamas_failure_syntax.cr)
still excludes a direct `fail =>` inside a block.

**Cancellation.** [Lowering](../src/adamas_v2/native/scheduler/program.cr)
resumes after the innermost cancelled scope. An earlier cancellation
can bypass a final return even inside a loop, event handler or an
assigned `try await` CSV iteration. Check the whole body for such
jumps, stopping at each nested task scope. When that inner scope is
itself last, check its exits recursively. Cancelling it before an
outer `return` still reaches the return. Cancelling it instead of its
own final `return` can reach the next iteration.

**Limits.** G6o counted even a cancellation after a return. A dead
tail could also reintroduce an implicit backedge. [G6p](#g6p-reachable-loan-uses)
refines both cases. Independent aliases and cursor pins still prevent
reuse. The rule adds no runtime storage or instructions and leaves cleanup order
and the ABI unchanged. Repeat the [G6o probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6o-verification)
when changing block dispatch, cancellation targets, typed failure
propagation, loop jumps or owner reuse.

## G6p. Reachable loan uses

A named byte view or struct loan can end once no reachable path
reads it again. In this [example](../spec/native/adamas_scheduler_loan_ends_spec.cr),
`dst` initially holds `"AB"`. The task reads one byte and overwrites
the buffer with `"Z"`. It returns 155 for `flag == 0` and 156 for
`flag == 1`.

```text
view = dst.slice
n = 0
while true
  n = view[flag]
  match "Z".encode_into(dst)
  when ok(k) then n += dst[0]
  else n = -10
  end
  scope do
    if false
      scope.cancel
    end
    return n
    n = view[0]
  end
end
n
```

The last read is `view[flag]`. The cancellation cannot execute and
nothing follows the return on that path. Replace `false` with
`flag == 0` and the cancellation can exit the scope, repeat the loop
and read the old view. The compiler rejects the overwrite. Returning
`view[1]` also requires the original storage.

**Reachable exits.** The [last-use pass](../src/adamas_v2/native/scheduler/loan_liveness.cr)
indexes a statement list until no path reaches its next statement.
At a branch it combines the exits of every possible arm. A later
return cannot erase an earlier alternative `break` or `scope.cancel`.
A loop consumes its own breaks. A task scope catches only cancellations
targeting that scope. Each explicit jump still requires the loans at
its destination. Returns and typed failures consume their payloads.
A child task's return cannot end its parent's execution.

**Conditions.** Track true, false or unknown through Boolean literals,
parentheses, `!`, `&&` and `||`. For `false && view[0] == 65` the
right operand is unreachable. For `view[0] == 65 && false` the read
still runs. Apply the same rule to `if`, `unless`, `while`, `until`
and guards. For a known `Int32` or `Bool` match subject, skip a
disjoint scalar pattern before testing its guard. Keep the fallback
until a pattern and its guard both succeed unconditionally. The
subject is always evaluated. Match exhaustiveness and guard purity
remain mandatory.

**Iteration.** A loop with a permanently true entry test can reach
its normal successor only via its own reachable `break`. A dynamic
test, listener or iterator may exit with zero iterations. Keep
sibling event handlers reachable after a returning handler. Carry
cancellation across both CSV cursors, even when the outer call is
wrapped in `position = try await ...`.

**Boundary.** Unknown predicates retain both paths. G6p alone uses
literal facts. [G6q](#g6q-known-local-values-in-loan-analysis) adds
local values. Neither correlates separate tests or infers enum
payloads. These facts affect only the last-use index for named loans.
[Lowering](../src/adamas_v2/native/scheduler/program.cr) still checks
dead source. Helper and cursor pins, moves, drops, FIFO dispatch,
the ABI and the allocation proof are unchanged. Repeat the
[G6p probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6p-verification)
after changing expression evaluation, patterns, block dispatch,
jump destinations or loan indexing.

## G6q. Known local values in loan analysis

A later mention of a slice or a borrowed struct does not keep the
loan live if a known local rules out the read. In this
[test](../spec/native/adamas_scheduler_loan_ends_spec.cr), `dst`
initially contains `"AB"`. Saving the flag takes a copy.

```text
enabled = false
view = dst.slice
saved = enabled
enabled = true
n = view[flag]
match "Z".encode_into(dst)
when ok(k) then n += dst[0]
else n = -10
end
if saved && view[0] == 65
  n += view[1]
end
n
```

The last read of `view` is `view[flag]`. The result is 155 or 156.
Changing `saved` to `enabled` makes the overwrite illegal. Reversing
the two operands also makes it illegal because the left operand runs
even when the result is already known to be false.

**Facts at reads.** On first demand in a task, the
[value analysis](../src/adamas_v2/native/scheduler/loan_values.cr)
walks the task from entry, using the same [control flow](../src/adamas_v2/native/scheduler/loan_liveness.cr)
as the last-use index. It records a fact by syntax reference at
each known read. Nested statement lists can therefore reuse an
enclosing assignment without seeing the final value of the local.
Each child or helper frame starts fresh. No facts pass back from a
child. Block parameters and match bindings mask outer values through
the guard and body. A bare `ok` can introduce a scalar binding or
select an outcome without binding anything. Mask a possible binding
inside the arm, but restore only definite bindings at its exit.
Otherwise `when ok then ok = true` could lose a real outer write.

**Transfer and joins.** Evaluate operands before updating the local.
Track `Bool` and `Int32` literals, copies, parentheses, Boolean
operators, equality and signed comparisons. Calls, arithmetic and
compound writes yield unknown values. No overflow or helper result
is predicted. After `if`, `unless` or `match`, keep a value only for
a local already tracked on entry when all reachable arms that can
continue agree. Returning and failing paths never participate in
that join. Normal task scope exit exports changes to outer locals.
A possible `scope.cancel` invalidates every local assigned in the
scope because the jump may bypass the final assignment.

**Repeated execution.** The entry values can prove that a `while`
or `until` test skips the body entirely. Otherwise, forget every
syntactic write in the body before examining a repeated test, any
delivery or the loop exit. Include compound writes, nested loops,
all `listen` handlers and both record and field cursors. A single
iteration can establish new facts for its own later statements.
Only values untouched by the loop survive it. This also covers a
zero-delivery exit, `break` and `next`. A write in dead code can
still cost precision at a repeat or a cancelling scope.

**Limits and refresh.** G6q alone keeps every path for an
unknown local. [G6r](#g6r-branch-facts-in-loan-analysis) adds
bounds implied by a test. Neither predicts arithmetic results,
call results or scheduling order. [Scheduled expressions](../src/adamas_v2/native/scheduler/expressions.cr)
cannot assign to a local in the current frame. If expression writes
become legal, join the skipped and evaluated right-hand sides of
`&&` and `||` before using any subsequent fact.
[Lowering](../src/adamas_v2/native/scheduler/program.cr) still
validates dead syntax. Cursor pins, ownership, drop order,
FIFO, emitted tests and the `no alloc` proof retain their existing
rules. Rerun the [G6q probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6q-verification)
when changing binding forms, scalar operations, writes, exits,
task capture or repeated delivery.

## G6r. Branch facts in loan analysis

An unknown input can still rule out a read on a particular path.
For example, a [scheduled caller](../spec/native/adamas_scheduler_linux_spec.cr)
can refill a buffer after the last reachable use of its view.

```text
count = await feed.read_into(buffer, 4096)
if count < 2
  return -1
end
view = buffer.slice(0, count)
value = second(view)
more = await feed.read_into(buffer, 1)
if count < 2
  value += second(view)
end
return value + more
```

Only `count >= 2` reaches the refill. Changing the second test to
`count <= 2` admits a read of the old bytes and must prevent reuse.
Likewise, inside `if x > 10`, a read under `if x < 5` is impossible.
Assigning `x = 3` before that test makes the read possible again.

**What a condition proves.** The [range analysis](../src/adamas_v2/native/scheduler/loan_ranges.cr)
refines a local on each edge of `if` and `unless`. It understands
parentheses, `!`, a Boolean used as a condition and comparisons
against a known scalar on either side. Integer bounds are inclusive.
Compute strict endpoints in `Int64` before narrowing to `Int32`.
Keep at most one excluded point. Forgetting an older exclusion may
cost precision. It must never discard either side of the gap.
For a tagged `Int32 | Bool`, `x != false` still admits an integer.
Only a direct Boolean operand can rely on there being two values.

**Evaluation order.** Index the left operand before considering the
right. The right of `&&` sees a true left operand and the right of
`||` sees a false one. Both conjuncts must hold on a true conjunction.
Both alternatives must fail on a false disjunction. The opposite
edges do not justify assuming either particular operand. A single
scalar literal in a `when` arm constrains the subject in that arm.
A guard constrains its own body. A failed guard can still reach
the fallback with the same subject. Mask binders before the guard.
Do not export facts about a possible binder such as bare `ok`.

**Continuations.** The [join](../src/adamas_v2/native/scheduler/loan_values.cr)
uses only arms with a normal successor. Retain identical facts, or
cover all reaching integer values with one interval. Other differences
become unknown. A copy keeps the fact established when it was read.
An assignment replaces the destination fact. Compound writes and
unproved results clear it. Apply the G6q zero-trip and write rules
before refining a `while` or `until` body on its entering edge.
A `break` can leave the loop with its condition still true. No loop
exit inherits a presumed final test. Cancellation still invalidates
possible writes, including a write before a skipped restoration.

**Limits and refresh.** This is a last-use proof for named slices and
struct loans. G6r alone cannot relate two unknown locals. Arithmetic
results, arbitrary sets of holes and correlations between alternative
arms remain outside this analysis. Lowering still checks every branch.
The scheduler, drop order, ABI and allocation verifier are unchanged.
Rerun the
[G6r probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6r-verification)
after changes to comparison semantics, tag coercion, binding identity,
expression effects, control transfers or the [use walk](../src/adamas_v2/native/scheduler/loan_liveness.cr).

## G6s. Relations between locals

**The question.** Can the previous slice still be read when neither
`x` nor `limit` has a known value? After an early return on
`x >= limit`, every continuing path has `x < limit`. A later test
`limit <= x` cannot reach the old slice. A write to either operand
can change that answer.

```adamas
if x >= limit
  return -1
end
saved = x
x = limit
# saved < limit still holds. x == limit now holds.
```

**Comparison and copy.** Track which of `<`, `==` and `>` remain
possible for each pair of visible locals. A comparison restricts the
outcomes on its true edge and their complement on its false edge.
Reverse the order when operands swap. Equality preserves a value
through a copy. A chain such as `a < b && b <= c` implies `a < c`.
Disequality alone supplies no direction and reveals no union tag.
Record each proved result at the comparison that reads the values.
Keep evaluated operands live even when the result is known.

**Invalidation.** Read the right side first. Remove every relation
involving a written binding before installing its new value. Copies
retain facts about the old value. Forget a shadowed name wherever it
appears in a pair, both on entry and on exit from the binding.
Join only normal continuations by taking the union of possible
outcomes for each outer pair. One unknown predecessor suffices to
make the result unknown. Apply G6q's invalidation before a repeated
header and after possible scope cancellation. No final test can be
assumed after a loop with a reachable `break`.

**Implementation and limits.** The [relation table](../src/adamas_v2/native/scheduler/loan_relations.cr)
stores both directions of a constrained pair. An absent pair admits
all outcomes. On a branch, propagate each tightening through its
neighbors until no pair changes. Two bits can be removed per directed
pair. An empty intersection supplies no new fact. Stop adding pairs
when the walk has more than 64 local names, matching the scheduler's
scalar frame budget. Continue invalidating facts even past this limit.
The compiler can then keep a loan live longer. It never requires a
runtime relation table. The [value walk](../src/adamas_v2/native/scheduler/loan_values.cr)
and [use walk](../src/adamas_v2/native/scheduler/loan_liveness.cr)
share facts by syntax occurrence within a single task frame.

G6s alone does not keep the comparison behind a saved Boolean.
Arithmetic dependencies, general disjunctions and loop fixed points
remain open. The ordinary compiler still checks every source arm.
The scheduler, allocation proof and cleanup code are unchanged. Repeat
the [G6s probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6s-verification)
after changes to comparison or copy semantics, binding identity,
control transfers, frame limits or last-use indexing.

## G6t. Stored Boolean origins

**The question.** Can a local flag replace a repeated comparison
without extending a loan? Consider this fragment after the last
unconditional use of a view.

```adamas
small = count < limit
saved = small
small = false
more = await feed.read_into(buffer, 1)
if saved && limit <= count
  total += view[0]
end
```

The right operand contradicts the comparison saved before the refill.
The old view is never read. Inserting `count = limit` before the test
makes that read possible. Keep the sampled Boolean in both programs.
Only the first can use it to prove a relation about the current count.

**Proof in both directions.** The [predicate walk](../src/adamas_v2/native/scheduler/loan_predicates.cr)
records a pure comparison or Boolean expression, its input names
and polarity. A copy or negated copy shares the defining occurrence.
Thus `small = !small` can invert a prior comparison without depending
on the new value of `small`. A selected edge refines the operands of
the saved test. Conversely, a known order or bound can resolve a
flag at a later read. Use the facts at that read, even when a
definition outside the arm has unknown operands. Never rewrite the
earlier read snapshots or evaluate the source expression again at
runtime.

Use G6r and G6s for comparisons, negation, true conjunctions and
false disjunctions. Include Boolean literal arms of `match`, guards,
and the entering edge of a loop. A disequality against a Boolean
literal implies the opposite bit only for a known Boolean result.
A union can have other inhabitants. A read on the evaluated left
side of a short circuit always counts.

**When to forget.** A write drops the target's origin and every
origin that reads that target. An intermediate flag can still have
its sampled value after its own inputs change. Following its link
back to those inputs is then impossible. Mask binders at entry and
exit. Project only origins whose carrier and inputs remain visible.
Keep the same definition and polarity on every continuing path.
Identical text written at different sites can lose precision.
Record even an input first seen in the right operand of a short
circuit so repeat and cancellation invalidation can find it. A
child task has its own index.

**Limits.** Admit locals, scalar literals, single expressions in
parentheses, the six comparisons, `!`, `&&` and `||`. Calls, indexing,
arithmetic and other unrecognized operations add no origin. Discard
a remaining self-dependency. Count each nested use of an input's
origin, including repeated uses, and decline a proof over 64 expanded
nodes. This compiler work limit keeps a chain of duplicated terms
from growing exponentially. It does not limit the source program.
Unknown results can extend a loan. Lowering still checks all arms
and emits the original tests. No scheduler, frame, drop or ABI
change is required.

Repeat the [G6t probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6t-verification)
after changes to reads, writes, condition lowering, comparison
semantics, joins, binding scopes or transfer targets.

### Decisions for the next gates

* **Open element types.** A rigid `U` alone cannot justify checking
  `same(x, [])`. A known `Array(U)` should give `same(xs, [])` its element
  type when symbolic container bodies are supported. Keep this separate
  from G4b's closed application keys.
* **Substitution order.** Before enabling nested input binders, carry the
  ordered substitution from checked signature selection into lowering.
  Reading bare binder positions from parameters is sufficient in G4a.
  It cannot recover both `K` and `V` from one `Map(K, V)` parameter.
* **Owners and effects.** In the proposed general profile, an
  unconstrained `type T` grants no implicit copy. Account for each owner
  by move, return or drop on every exit. Two consuming uses require a
  declared copy capability or a different borrowing signature.
  `same(x, x)` is valid today because the entire G4a domain is copyable.
  Qualify that bound explicitly before widening the domain of an existing
  signature. Ignoring a parameter can incur a drop. Include drops and
  selected callees on success, failure and cancellation in `no alloc`,
  `no raise` and typed failure checks. Keep those proofs separate.
* **Specialization and ABI.** A shallow graph with `k` independent
  Boolean or integer formals can demand `2^k` distinct bindings. Charge
  unique specializations per declaration and per build before growing
  terms enter the profile. Report the declaration, limit, count and
  demanding site. A repeated demand must not consume a new instance.
  G4a currently relies on the aggregate compile budget and depth guard.
  A future native export must name a concrete instance and its checked
  ABI. Generic source imports need a separate interface contract.
  Future `explain` output should show the substitution, failed obligation
  and source of every effect. G4a admits no generic effect or export ABI.

## Three ways to express a generic signature

The three forms are designed to produce declaration-owned type formals in
one signature representation. Retain the authored binder or inference
provenance and its span for errors. [G5](#g5-private-declaration-inference)
defines the inferred case. The scalar boundary below covers explicit binders.

1. **Infer a bounded private signature.** The initial inference candidate is
   a private function whose body returns its parameter directly. Its
   signature is equivalent to an explicit `T -> T`. Derive that signature
   once from the declaration. Call sites instantiate it independently.

   ```text
   private def identity(value)
     value
   end
   ```

   A body such as `value + value` requires an explicit, checked signature
   when the necessary capability is absent from the initial inference profile.
   Exported generic interfaces require explicit binders, argument types and
   a result. Concrete named types resolve in the ordinary type namespace.

2. **Introduce a type formal where it is first used.** `type T` in an input
   restriction introduces `T` for the rest of the signature, including
   later input restrictions, the result and the constraint clause. A result
   position inside a callback restriction is still inside an outer input.
   The bound formals are available in type positions in the body.

   ```text
   def swap(a: type T, b: T)
   def first(items: Array of type Item) -> Item
   def transform(items: Array of type Item, fn: Item -> type Result)
   ```

   These are signature fragments. An exported `swap` or `transform` needs
   its own explicit result in addition to what is shown. Walk the signature
   in source order. An explicit binder reserves its unqualified name in the
   signature. An earlier unqualified use is a use-before-binding error,
   even if an import provides a concrete type with that name. From the
   binder onward, an unqualified use denotes the formal. A qualified name
   such as `Frames::Item` can still denote the imported concrete type.
   Reject duplicate binders, shadowing an enclosing formal or a
   lexically defined concrete type, undeclared type names, and a first binder
   in the declaration's own result or constraint clause. Keep binder identity
   and source spans for nested applications and callback restrictions.

   The first executable binder slice targets direct public root definitions
   in the experimental `.adm` profile. It admits simple positional
   type-variable input restrictions and an explicit `->` result referring
   to a bound variable. The scalar slice checks collisions with the
   intrinsic scalar names and concrete declarations in the same source
   unit.

   The same profile accepts unary `Array of ...` and `Array(...)` inside
   input restrictions, including nested Array applications. Each element
   position accepts a bare formal reference or `type` binder. Array is
   reserved as a concrete type name in these signatures. An ordinary
   input parameter may have a unary callback restriction such as
   `Item -> type Result`. The callback input and output each take a
   bare formal reference or binder. The outer result may reference a bound
   formal directly or under nested `Array(T)` applications. The `of`
   spelling remains input-only in explicit generic signatures. The
   declaration inventory preserves ordered formal handles in these positions. Scalar call matching
   and native publication require bare formal parameter restrictions.
   G3 matches the Array restrictions on typed inputs. G4b adds literal
   context. G4c checks direct unary callback arguments.

   Nominal, labelled, defaulted and concrete input
   restrictions require their own qualification. Import lookup and
   qualified concrete references belong to the type-lookup slice.
   G4a permits a parameter or a composition of scalar generic calls
   whose projected result denotes the declared formal. Equal concrete
   types cannot justify a return from another formal. G4d checks
   operations that require a declared capability.

3. **Name a constraint when the body needs a capability.**

   ```text
   def max(a: type T, b: T) -> T
     where T is Comparable
   ```

   The [first profile](#g4d-named-constraints) uses a nominal contract
   with resolved identity and typed members. Check the actual type
   against that contract and check a public generic body against its
   declared capabilities in its declaring module. Select ordinary overloads
   in the body using that checked environment. Specialization may supply
   the concrete implementation of a selected contract member. Virtual
   dispatch requires a later check. It does not reopen overload
   selection against methods available only on the concrete type or in a
   caller's scope. A richer actual type cannot satisfy an undeclared body
   requirement. Start with a single conformance declared by the concrete
   type's owner. Keep retroactive and overlapping conformances outside this
   slice. Structural `where source responds_to? read` remains guard-only
   until selector evidence and callable obligations have separate rules.
   Selector presence permits a branch test. The call in that branch still
   needs a callable signature.

## How a call determines its type

The experimental G3 HIR lane consumes already-checked positional argument
facts from one isolated captured `.adm` root. It authenticates the argument
handles and the source-owned type identities. The caller supplies checked nonliteral types. G4b reconstructs
literal terms from the same captured source. The profile's unary `Array` constructor
requires a clear root name. Captured unary generic classes and structs carry
exact constructor identities for comparison. Source class assignability
uses a bounded chain of explicit superclass paths between single-contribution
root classes. An unresolved ancestry edge, reopened class, incomplete
declaration accounting, or exhausted type-depth budget keeps the
corresponding input unknown. Bare scalar facts without a result expectation
keep their existing applicability rule. Scalar execution continues to use
the existing body checks.

After all input facts arrive, G3 applies invariant equalities in authored
order, then checks the bare arguments in authored order. A known expected
type for the bare result checks the solved input binding. General type
lookup, native callbacks, container body checking and lowering, and a
command-line `explain` interface need separate admission.

Use canonical nominal identities, constructors and ordered type arguments,
closed unions, declaration-owned formals, and unresolved call-local
variables as distinct facts. A type formal can appear in many calls.
Create fresh variables for each candidate at each call, even when supplying
another invocation of the same declaration as an argument. Publish only
solved substitutions with source-backed provenance.

For each eligible declaration, collect the following facts before committing a
binding. Two different evaluation orders of the constraint collector must
produce the same substitution or the same scoped diagnostic. This rule
changes type checking only. Runtime argument evaluation follows source order.

1. Collect equality evidence from explicit type arguments when defined,
   determined receiver bindings, and known invariant constructor
   applications with the same constructor and arity. For example
   `Array(T) = Array(Animal)` determines `T = Animal`. Every equality
   source must agree. An argument typed only by checking against the
   candidate's expected type does not itself supply independent evidence.
2. For variables without a rigid input binding, collect independently
   synthesized bare actuals. Repeated occurrences must agree exactly.
   Wait for any unfinished input that could provide rigid evidence or
   synthesize an independent type. A lambda's result can contribute once
   its parameters are known and its body synthesizes a type without using
   the formal it would bind as an expected result. Record the exact
   callback source, resolved parameter types, and the checked captures or
   calls used to synthesize its result. Delay the decision while any of
   that independent evidence is pending.
3. Expected-result equality can supply a binding for a still-free
   variable after the independent input witnesses are settled. For
   example, a declared result of `Array of T` checked against an expected
   `Array of Animal` can determine `T = Animal` for a call with no
   independent `T` evidence. A bare declared result of `T` uses context
   only for assignability. If the input had already determined `T = Dog`,
   check the resulting `Array of Dog` against `Array of Animal` and
   report the invariant mismatch. An empty literal that requires an
   expected element type can wait for a solved binding. When no progress
   is possible, request an annotation for a known context-dependent cycle
   or keep the call `Unknown` for unfinished source evidence.
4. With a fixed substitution, check ordinary argument and result
   assignability, known callable shapes and declared constraints.
   A supported conflict gets a diagnostic at the call and relevant
   argument or binder spans. An unsupported or incomplete lookup remains
   `Unknown` and blocks final selection if relevant. Report an unresolved
   variable with the smallest applicable annotation site. Numeric literal
   defaulting and conversions have dedicated rules. The first scalar
   witnesses use explicit `Int32` width and `Bool`.

There is no fallback search for a common ancestor, union or numeric
conversion when bare inputs disagree. Use exact structural unification
with an occurs check for type equations such as `T = Array(T)`.
Run dependent checks on a deterministic, bounded worklist. Budget
constraint steps, term depth and candidate attempts. A relevant pending
check or a budget stop cannot authorize a specialization. Provide one
stable diagnostic for the first failing obligation in canonical order.
For G3, retain the fact that fixed the formal and the later failing
obligation as structured evidence. In `append(dogs, animal)`, the
invariant `Array(Dog)` argument fixes `T = Dog`. The separate argument
of type `Animal` fails the subtype check against `Dog`. Record the
formal, normalized types, reason and both authored argument spans.
Render the human diagnostic and machine-readable explanation from those
facts. Reverse evidence traversal and require the same complete result.
An editor fix-it must identify its captured revision and exact edit span.
Test that applying it to the same revision resolves the diagnosed
obligation or exposes the next genuine error.
Bound optional diagnostic recovery separately from type inference. Recovery
proposals carry authored spans and have no authority over the checked type
or call result. Exercise a valid overloaded expression and a nearby invalid
one in both cold and warm checks. Record solver and diagnostic work separately.

Resolve a call against the complete visible candidates before checking the
selected body. Keep candidate lookup and its macro and visibility barriers
on the owning snapshot. A single proven eligible candidate permits the
first implementation slice. An unsupported competitor, unresolved macro,
or overlapping viable candidates must remain visible in the outcome.
Body failure refuses the selected call. Any later overload ranking needs
a separate contract and paired competing witnesses.
Consider an opt-in explanation of a changed overload selection once
old and new selections can be compared with their resolved inputs and
candidate sets. Use an import edit with identical consumer bytes as the
falsifier. Require the current result to agree with a clean check.

## Containers, unions and Object

An explicit `Array of Animal` has a fixed element type. In
`append(animals, Dog.new)`, the invariant application determines
`T = Animal` and the `Dog` argument passes assignability if it is a subtype.
The `append` signature is `def append(items: Array of type T, item: T)`.
Passing a mutable `Array of Dog` as `Array of Animal` would let an alias
insert a `Cat` into the dog array and is refused. Read-only covariance needs
its own mutation and capability contract.

Contextual literals may check against a known element type. A homogeneous
literal can fix its own element type. A literal such as `[Dog.new, Cat.new]`
inferring a closed union is a separate proposed literal rule. It needs a
canonical member set and representation. Following construction, `push`
checks against the fixed element type. Mutation cannot widen it.
`Array of Object` expresses an explicit heterogeneous container, including
value kinds in the proposal. Boxing, copy and drop, layout, and dispatch
for open `Object` follow separate runtime contracts. A known finite union
can support static branch refinement before any open dispatch is admitted.

## Demand, recursion and completed identities

After selection, reserve a provisional instance for the exact declaration,
solved substitution, checked receiver and argument context, and applicable
body options. Check the demanded body and its result against that binding
before publishing typed IR or handing the instance to native lowering.
Reuse completed specializations only where the
[semantic identity and publication rules](SEMANTIC_SDD.md#publication-invalidation-and-handoff)
permit it. In particular, a request-local variable, provisional method key,
or bare source node reference cannot authorize shared or persistent reuse.

G4a also rejects uncalled cycles among explicit root declarations in the
selected scalar graph. The native graph refuses reachable recursive
instances. A later same-instance recursive group can reserve one identity
and solve a bounded dependency cycle if its result contracts and typed
facts are available. A growing sequence such as `grow(T) -> grow(Array(T))`
needs a separate specialization-count and depth guard, even with a
declared result type.
Report a bounded failure rather than emitting an incomplete artifact.
Layout, passing mode, allocation and reclamation are downstream
obligations of the [layout](LAYOUT_ABI_SDD.md) and [memory](MEMORY_SDD.md)
frontiers.

## Implementation consequences and pressure cases

### Known inputs and rigid declaration formals

The [formal matcher](../src/adamas_v2/semantic/project_hir/project_hir_type_unifier.cr)
authenticates an exact call and declaration. The
[signature projection](../src/adamas_v2/semantic/project_hir/project_hir_formal_shape.cr)
translates the admitted Crystal `forall` signature into declaration-owned
formals and positional restrictions. A direct scalar formal needs a
position-to-type binding and an equality check on repeated uses. With the
proposed invariant `Array of T` restriction, a typed array supplies the
corresponding element equality.

G1's [argument facts](../src/adamas_v2/semantic/project_hir/project_hir_call_arguments.cr)
pair a checked `Int32` or `Bool` type with its source argument handle. The
caller is responsible for checking the expression. The matcher accepts one
fact per actual argument from the exact HIR capture. Facts with duplicate
slots, foreign ownership or unsupported types produce `Unknown`. For an
eligible call of matching arity, missing facts yield a `Pending` result
with source-ordered argument handles. Recheck through the same matcher when
more facts are available. A completed mismatch names the first authored
argument whose type disagrees with an earlier use of the same formal.
This order is independent of the order in which facts arrive.

A solved substitution establishes applicability for that candidate.
Selection against the complete visible candidate set and subsequent body
checking have their own evidence and results. Pending data belongs to the
owning snapshot and stays outside persistent reuse.

A generic declaration checks its body with its own formals held rigid.
For example, in `relay(x: type T) -> T`, a call to a generic `same(x, x)`
can bind the callee's fresh formal to the caller's rigid `T`. A call
`same(x, 1_i32)` in that body conflicts at the call even when the only
consumer passes `Int32`. A type key for a symbolic actual must be justified
by the actual expression and the caller's checked scope.

### Declaration checks and interface reuse

A checked explicit signature gives importers the type inputs they need
before they can demand executable code. This removes caller-driven
inference of exported signatures. A constrained body uses the declared
capabilities and the declaring environment. Check and record supported
type obligations against the declaration and its dependencies. Keep
representation and executable body obligations on the demanded instance.

With an unchanged interface and resolution inputs, an implementation-only
edit can preserve an importing caller's substitution. A valid edit still
refreshes body-dependent IR and output. If a body declared `T -> T` is
changed to return `true`, both cold and warm checks must refuse publication
even when the importing caller's binding to `Int32` remains valid.
An added overload, conformance or relevant macro changes the resolution
inputs. Reusing a selection or an artifact requires its own dependency
evidence.

The existing `.cr` lane also depends on lookup effects outside the
declaration. In the [native macro refusal fixture](../spec/native/native_generic_free_function_spec.cr),
the pinned prelude macro `record` takes priority over an otherwise
matching local generic `record`. Keep lookup evidence at the profile
boundary even when the generic signature is explicit.

### Candidate context and representation

Two overloads with `Array of Int32` and `Array of Bool` each supply an
element type for `decode([])`. Keep each contextual check in its own
candidate. When both candidates are proven viable in the same closed scope,
the call is ambiguous. An explicit `decode([] of Int32)` can select one.
A relevant incomplete candidate still blocks completion. Reversing
candidate order must preserve the refusal and the annotation site.

The current [native graph builder](../src/adamas_v2/native/project_native_call_graph_builder.cr)
checks the call signature before consulting its graph-local memo. A
completed entry uses the source unit, declaration and scalar parameter
types within that captured graph. A second `Int32` call can share the
lowered body and still performs call checks. A `Bool` call needs a different
entry. This is an in-memory reuse boundary. Measure repeated calls and
distinct instances separately before claiming a compiler speedup. For
general types, parameter passing, representation and reference handling
still depend on the actual type and target. Use the
[imported generic layout probe](LAYOUT_ABI_SDD.md#falsifiers-and-first-representation-pressure)
to check those dependencies when the source type key stays the same.

At baseline `61432a8`, using Crystal pin `73ea5c2b1bc3`, a source probe
with `identity(true)` as the condition and three `Int32` calls in its branches
produced four call edges and two checked bodies. All three `Int32` edges
pointed to the same body. The probe called the graph builder with the
normal source capture and pinned macro admission. Eleven semantic examples
and eight native refusal examples also passed. Positive native executable
checks stopped at a host `/usr/bin/ld` hash mismatch with the toolchain
manifest. Refresh the graph evidence when source capture, signature checks
or the pin changes. Recheck execution with the manifested linker.

## Falsifiers

Typed HIR fixtures may exercise rules before the source spelling or represented
type has an executable lowering. Every fixture records the layer it proves.
Claims about execution additionally require the normal product compilation path.

| Probe | Required observation |
|---|---|
| [Explicit scalar identity](../spec/native/adamas_generic_scalar_spec.cr) at `Int32`, `Bool`, and `Int32` again | Fresh substitutions at all calls. Two distinct completed monomorphic bodies. The repeated `Int32` call reuses its instance in the same sealed graph. |
| [Static array type keys](../spec/semantic/adamas_static_array_type_spec.cr) across bracket and constructor forms | The G5 binding retains the exact element and length. Shadowing or an element from another source capture prevents admission. |
| [Move-only wrappers](../spec/native/adamas_scheduler_generic_owner_spec.cr) and [native lifetime checks](../spec/native/adamas_scheduler_generic_owner_lifetime_spec.cr) | Reverse copyable and owning instantiation order. Suspend after a move, cancel before and after handoff, force admission failure and compare live objects, allocations and releases across slot reuse. |
| [Imported generic structs](../spec/native/adamas_scheduler_generic_module_spec.cr) with disjoint same-named templates, changed dependencies and phantom parameters | Preserve original owners and ordered arguments. Reject hidden getter types and handle-bearing actuals. Revalidate the new capture and execute the original one. |
| [Scheduled array specialization](../spec/native/adamas_static_array_specialization_spec.cr) with reordered wrapper parameters, equal-width shapes and changed imports | Only a stored extent seeds a constant. Scope escape and local-only elements fail. A changed element or length invalidates the transfer. The target rejects a mismatched carrier. |
| [G5 private forwarder](../spec/semantic/adamas_private_generic_signature_spec.cr) with consumers before and after the declaration, all six orders of three distinct arguments, no uses and an invalid use | The normalized signature is byte-identical. A changed body that returns a constant requires explicit annotations even with zero callers. |
| [G1 scalar facts](../spec/semantic/adamas_local_generic_inference_spec.cr) from two interleaved calls, in either completion order, plus a duplicate and two foreign-capture cases | Missing slots are explicit. Each call completes independently. The conflicting argument span is stable. Invalid evidence yields `Unknown` and cannot complete a call. |
| `same(1_i32, true)` and its reversed restriction traversal | One repeated-variable conflict. No substituted instance or artifact. An expected bare result does not change eligibility. |
| `wrong(left: type T, right: type U) -> T` returns `right` at an `Int32, Int32` call; `wrong(value: type T) -> T` returns `1_i32` at an `Int32` call | The body check uses the declaration's formals. Both bodies receive a source-local diagnostic and produce no executable. |
| Bare `same(dog, cat)` under an expected `Animal`; `same(dog, dog)` under the same expectation | The mixed inputs conflict. The two dogs determine `Dog`, which is assignable to `Animal`. |
| `pack(dog, cat)` with two bare `T` operands and declared result `Array of T`, under an expected `Array of Animal`; repeat with two dogs | The mixed inputs conflict before result context can bind `T`. The uniform inputs fix `T = Dog` and the result assignment fails on invariance. |
| `append(animals, dog)` with either constraint traversal order; a deferred producing expression for `animals` | Each complete view determines `Animal` from the array. No early `Dog` or mismatch result is published while relevant source evidence is pending. |
| `append(dogs, animal)` under both evidence traversal orders | The structured refusal records `T = Dog` from the invariant array and `Animal` failing the resulting subtype check, with the same two source spans in both orders. |
| Nested `Array(Array(T))` matched against a typed array; a differing inner constructor or mutable alias | Ordered structural equalities solve the nested formal. Constructor mismatch and the unsafe dog-array alias are refused. |
| `same([], [1_i32])` in either solver order; `same([], [])` with declared result `T`; an unbound `T` in a declared result `Array of T` with an invariant expected array | The known literal can type the first empty input. The two empty inputs need an annotation even if `T` has an expected assignability bound. The invariant expected array can bind `T` in the third case. |
| [G4a relay](../spec/native/adamas_generic_scalar_spec.cr) with `same(x, x)` and `same(x, 1_i32)`, then no caller for the invalid body | The first call binds the inner formal to the outer rigid one. The second conflicts at `1_i32` even when no consumer demands that body in the selected graph. |
| Two closed array overloads with `decode([])` and `decode([] of Int32)` in both candidate orders | The first call is ambiguous at the same authored span. The annotated call chooses the `Int32` overload. |
| Callback result depends on a known parameter type; repeat with a callback input and result both depending on the same unresolved formal | The first lambda can determine a distinct `Result`. The cyclic dependency needs an explicit type. |
| A second candidate with a different binding, an unresolved competitor, and a selected wrong-result body | Candidate-local bindings cannot leak. Ambiguity or relevant unknowns refuse. A body error leaves the selected declaration identifiable and produces no artifact. |
| Duplicate binder, unknown bare name, callback binder, and output-only binder | Diagnostics identify the malformed occurrence. The callback binder appears in the normalized ordered signature and is visible in the result restriction. |
| An explicit `type Item` before and after importing a concrete `Item`, with a qualified concrete reference and an earlier unqualified reference | The imported name leaves the formal's identity intact. The qualified name resolves to the imported type. The earlier unqualified reference fails at its own span. |
| `where T is Comparable` with a matching type, a type that merely has a same-named method, and a body using an undeclared extra operation | Nominal conformance is required. The body cannot strengthen the declared contract implicitly. |
| An ordinary overload callable under the bound and a more specific overload for one conforming type, alongside a contract member with distinct implementations | Both specializations keep the ordinary selection checked in the declaration. The contract call reaches the matching implementation. Competing foreign conformances are refused. |
| A chain of overloaded calls with a late invalid operand, then its repair | Checking and diagnostic recovery have separate bounded work. The cold and warm checks report the same primary error and span on the invalid source. Repair clears the diagnostic and permits a complete result. |
| `T = Array(T)`, a same-key recursive call, and successively larger specializations | The type equation fails the occurs check. The first lane refuses recursion. A future recursive lane treats a repeated instance as one dependency and growing keys as a bounded failure. |

Stop admission on traversal-dependent outcomes, leaked candidate bindings,
implicit widening, unknown-to-complete promotion, or publication after a
failed body check. Each future implementation slice owns an executable
counterexample and a rollback in the [plan](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md).
