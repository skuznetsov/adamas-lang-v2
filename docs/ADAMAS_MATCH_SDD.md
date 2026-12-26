# Exhaustive match in Adamas

The experimental native scalar compiler accepts a match expression in an
isolated `.adm` root. Give the subject on the same line as `match`. Start the
first `when` on the next nonblank, noncomment line. Ordinary `case`, calls
such as `match(x)` and `text.match(x)`, local variables named `match`, and
Crystal sources keep their existing syntax.

```crystal
enum Kind
  Data
  Control
  Padding
end

def score(kind : Kind) : Int32
  match kind
  when Kind::Data then 42
  when Kind::Control, Kind::Padding then 0
  end
end

score(Kind::Data)
```

Evaluate the subject once and run only the selected arm. Check every arm
even when the subject is constant. An arm may contain several statements.
Its final value contributes to the result unless the arm exits the enclosing
function. All continuing arms must produce the same scalar type. Returning
a view, a remainder or an output handle is forbidden. An arm cannot create a
new local for use after the match or consume a view with `take_u16_be`.

## Coverage

| Subject | Patterns | When to write `else` |
| --- | --- | --- |
| `Bool` | `true`, `false` | If exactly one value is missing |
| Closed unit enum | Qualified members such as `Kind::Data` | If members are missing |
| `Int32`, `UInt64`, or `UInt32` in its borrowed export scope | Literal values of the same type. Unsigned literals require `_u64` or `_u32` | Always |
| Direct call with declared errors | One separate `ok` or `ok(name)` arm and qualified error members | If error members are missing |

Repeated patterns, empty bodies and an unreachable fallback are errors.
Integer spellings that denote the same value count as duplicates. A closed
enum must have a unique root declaration with distinct unit members accepted
by the declared-domain index. Matching uses private tags. Members of different
enums remain distinct even when their names and authored integers coincide.
The enum type is preserved through locals, branches, arguments and helper
results. Its private representation cannot cross the public C ABI.

## Handling a fallible call

```crystal
enum ReadError
  Short
  Invalid
end

def read(x : Int32) : Int32 fails ReadError
  if x < 0
    fail => ReadError::Invalid
  end
  x + 1
end

match read(41)
when ok(value) then value
when ReadError::Short then 0
when ReadError::Invalid then -1
end
```

The error domain may be a union of declared enums. The success payload is
read-only and scoped to its arm. Nested bindings may shadow the same name.
The previous binding is visible again in sibling arms and after `end`.
Use bare `ok` to discard the payload. An error fallback cannot replace
the success arm or catch checked overflow. A `try` or `fail =>` inside an
arm uses the enclosing function's failure channel.

The compiler records the original subject, arm order and dispatch keys.
It replays coverage against the captured source tree and resolved callee,
then verifies reads against the innermost success binding before emission.
Adding a variant rechecks an unchanged consumer in a reused compile session.
Without a fallback the diagnostic lists the missing variants. Removing the
last uncovered variant makes an existing fallback unreachable.

## Boundaries and verification

This slice covers native scalar expressions and their hosted exports.
Primitive failure channels still use the existing handling forms. Guards,
payload-bearing enum constructors, general destructuring, generic call-graph
lowering, cross-file public sum types and their ABI evolution are separate work.

Run the focused checks with the repository's pinned Crystal and a verified
native toolchain manifest.

```sh
crystal spec spec/frontend/adamas_match_spec.cr spec/native/match_refusal_spec.cr \
  spec/native/match_borrowed_spec.cr spec/native/product_compatibility_spec.cr -e match
```

The product checks run observing executables and C clients in debug and
release. Refusals check source diagnostics and the absence of published
artifacts. The reused-session tests change declarations between compilations.
The scalar-tree tests replace a read with an outer or sibling binding.
Compare the complete results of `scripts/run_whole_ast_differential.py` to
the parent revision when changing the parser.
