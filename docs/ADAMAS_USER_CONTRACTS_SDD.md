# User contracts in experimental Adamas

Use `--experimental-adamas` with an `.adm` source. The native compiler checks
the contract's placement, names, types and purity during the build. It
rejects a predicate that folds to false. When a condition depends on input,
the generated program checks it in both debug and release.

## Functions and methods

```adm
def consume(x : Int32) : Int32 no alloc
  requires(x >= 0)
  requires(x <= 42)
  ensures(x == 0)
  ensures(result == old(x))
  count = 0
  while x > 0
    invariant(x >= 0)
    invariant(count >= 0)
    x -= 1
    count += 1
  end
  count
end

consume(42)
```

The call starts with `x` equal to 42. At the end, `x` is zero, `old(x)` is
still 42 and `result` is 42. Changing the second postcondition to
`ensures(result == x)` makes this call trap.

Place all `requires` clauses first, then all `ensures` clauses, then the
executable body. Each group is optional. A clause takes one parenthesized
Bool expression. The rules apply to concrete scalar `def` bodies, including
methods on the closed objects below, and to scalar C exports declared with
`fun`. Write optional signature clauses in the order `fails E`, `no alloc`,
[`no raise`](ADAMAS_NO_RAISE_SDD.md). A violated contract traps without
unwinding.

1. Evaluate the arguments once. The callee checks each precondition in
   source order before executing the body.
2. Evaluate the body's result once. On a normal return, check every
   postcondition in order before publishing the result. This includes
   values selected by `if` and `match`, as well as a final call. In a
   concrete scalar project function, an early `return value` follows the
   same rule. [Deferred cleanup](ADAMAS_SCOPE_CLEANUP_SDD.md) runs after
   the operand and before the first postcondition.
3. A direct `fail =>`, a propagated failure or an arithmetic overflow in
   the body has no success result and skips the postconditions. A failure
   recovered into an ordinary value inside the body follows the normal
   return rule.

In `ensures`, a parameter name reads its current value. `old(x)` reads
the original argument, even after reassignment. `old` accepts just a named
parameter or an immutable receiver field. It cannot evaluate an arbitrary
expression, refer to a body local or nest another `old`. Only `ensures` can
read the return value as `result`. A parameter or body local called
`result` would be ambiguous in a function with postconditions and is
rejected there. Elsewhere it remains an ordinary bound name. A parameter
named `old` cannot shadow a snapshot call in a postcondition.

## Object and loop invariants

```adm
class Interval
  def initialize(@low : Int32, @high : Int32)
    invariant(@low <= @high)
  end

  def width(delta : Int32) : Int32 no alloc
    requires(delta >= 0)
    ensures(result >= old(delta))
    @high - @low + delta
  end
end

interval = Interval.new(1, 43)
interval.width(0)
```

An initializer binds all its scalar fields before checking its invariants.
Those clauses are the only statements permitted inside this initializer.
Every construction checks them, even when the caller never uses the
object. A method receives the fields by value. No admitted operation can
mutate them, so a successful check holds for the object's lifetime.

Object contracts use the single-file closed stack profile. It requires
fresh local objects, typed scalar fields and fully resolved, bounded calls.
It excludes reference fields, escaping objects, mutation, recursive
object calls, inheritance and combinations of object invariants with
C exports or typed failures. A contracted C function marked `no alloc`
can still use the existing getter-only class profile with empty
initializers. A program outside these profiles is refused before it can
reach an instance backend that would omit a check.

Write loop invariants first inside a `while` body. They run at the head,
**before** evaluating the condition, on entry and after every completed
iteration. This includes zero iterations and the last test that exits the
loop. The expressions can read parameters and scalar locals already bound
before the loop. A loop must also have an executable body.

## Comparisons and membership

Contract predicates follow the [scalar comparison rules](COMPARISON_NORMALIZATION_SDD.md).
In `0 <= x < 10`, both comparisons must hold. The compiler checks every
adjacent pair for compatible types, even after a false pair. At runtime
a false comparison skips all later operands. A computed middle operand
runs once. Explicit parentheses keep a nested comparison as a single
operand. For example, `true == false == false` is false, while
`(true == false) == false` is true.

For an `Int32` operand, `x in (0...10)` and `0 <= x < 10` test the
same bounds. `x not in [-1, 0]` excludes two literal values. The list
or half-open range uses signed `Int32` literals and adds no allocation.
`and` and `or` retain the precedence and short-circuit behavior of
`&&` and `||`. Use `!` for Boolean negation. The word `not` remains
an identifier outside `not in`.

## Predicates and failure behavior

- Predicates admit `Bool`, `Int32`, `UInt32` and `UInt64` where the
  enclosing native profile supports them. Comparisons require matching
  types. Booleans support equality, `!=`, `!`, `&&` and `||`. Ordered
  integer comparisons preserve signedness. Binary `+`, `-` and `*` accept
  only `Int32` operands and check for overflow. The compiler type-checks
  both sides of a logical expression. Runtime evaluation short-circuits.
- Calls, assignment, allocation, view handles, output handles, propagation
  and other effects are rejected. A `no alloc` helper can still have side
  effects, so it cannot be called in a predicate. An unused declaration
  with a malformed contract also fails compilation.
- A false dynamic condition or arithmetic overflow inside a predicate
  terminates the program via `llvm.trap`. There is no heap allocation,
  recovery value or typed failure on this path. A caller that expects bad
  input should model that outcome with `fails`. An unchecked predicate
  never becomes an optimizer assumption.
- The C ABI follows the same rules. A mapped export checks its output
  pointer first, preserving the invalid-argument status. It writes the
  result only after successful postconditions. A contract violation traps
  the host process too. It has no C status code.
- Explicit root declarations take precedence over contextual spellings.
  For example, a program that defines `def old(x : Int32)` can still call
  `old(42)`. An unbound direct call to `requires`, `ensures`, `invariant`
  or `old` selects contract syntax. To avoid ambiguous bindings, a program
  using this syntax cannot also declare functions or methods with these
  names or `result`. Crystal files retain ordinary call semantics.

The compiler derives guards from the original syntax and validated slots.
The project validator checks the source roots, signature and presence of
the guards again before emission. The compiler does not prove arbitrary
predicates for every possible input or infer loop invariants.

[Native contract tests](../spec/native/user_contracts_spec.cr) exercise
success, failed guards and invalid programs. The [product compatibility
tests](../spec/native/product_compatibility_spec.cr) check the C and C++
boundary and the Crystal profile.
