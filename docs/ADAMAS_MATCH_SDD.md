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

## Payloads and guards

Use positional arguments in both constructors and patterns. Their order and
types must agree with the declaration. A unit variant takes no parentheses.
A field name in the declaration documents its meaning. A name in a pattern
introduces a read-only local for that guard and body. Use `_` to discard a
field. A nested variant or literal tests a field before the guard runs.

```crystal
enum Packet
  Data(code : Int32, ready : Bool)
  Done
end

match Packet::Data(42, true)
when Packet::Data(code, ready) if ready then code
when Packet::Data(_, _) then 0
when Packet::Done then -1
end
```

Evaluate constructor arguments once in source order. Evaluate a guard only
after the pattern matches. A false guard continues with the next arm of the
same match. Even a constant true guard contributes no coverage. A guard must
produce `Bool` and cannot assign, consume a view, stage output or propagate
failure. Checked arithmetic overflow retains its usual behavior.

## Coverage

| Subject | Patterns | When to write `else` |
| --- | --- | --- |
| `Bool` | `true`, `false` | If unguarded arms leave a value uncovered |
| Closed enum | Qualified members, with one pattern per field | If an unguarded case or combination of fields is missing |
| `Int32`, `UInt64`, or `UInt32` in a borrowed export | Literal values of the same type. Unsigned literals require `_u64` or `_u32` | Always |
| Direct call with declared errors | `ok`, `ok(name)`, `ok(Variant::Member(...))` and qualified error patterns | If some errors are uncovered. Success must be covered separately |

The compiler checks patterns in source order. An unguarded pattern makes
later subsets unreachable. An earlier guard can fail, so a later arm may
repeat the same pattern. A redundant `else`, an empty body and duplicate
alternatives are errors. Integer spellings with equal values count as
duplicates. A comma can group alternatives that require no bindings or
nested tests. Use a separate arm for each pattern that binds or tests fields.

Coverage considers combinations of nested enum tags and Boolean values.
A binding or `_` covers every value of its field. An integer field needs
one of these catch-alls or an enclosing fallback. In this example, removing
either `true` or `false` leaves `Envelope::Wrapped` incomplete.

```crystal
enum Packet
  Data(code : Int32, ready : Bool)
  Done
end

enum Envelope
  Wrapped(packet : Packet)
  Empty
end

match Envelope::Wrapped(Packet::Data(42, true))
when Envelope::Wrapped(Packet::Data(n, true)) then n
when Envelope::Wrapped(Packet::Data(_, false)) then 0
when Envelope::Wrapped(Packet::Done) then -1
when Envelope::Empty then -2
end
```

Two fields in the same pattern cannot bind the same name. A nested pattern
may shadow an outer local. The previous binding is visible again in sibling
arms and after `end`. A complete nested enum value can be bound, passed to
a helper or matched again. Different enum types remain distinct even when
their members have the same spelling and authored integers.

## Handling a fallible call

```crystal
enum Packet
  Data(code : Int32, ready : Bool)
  Done
end

enum ReadError
  Short
  Invalid(code : Int32)
end

def read(x : Int32) : Packet fails ReadError
  if x < 0
    fail => ReadError::Invalid(x)
  end
  Packet::Data(x, true)
end

match read(42)
when ok(Packet::Data(n, ready)) if ready then n
when ok(Packet::Data(_, _)) then 0
when ok(Packet::Done) then 1
when ReadError::Short then -1
when ReadError::Invalid(code) then code
end
```

Use bare `ok` to discard the success value or `ok(name)` to bind it. The
success and error channels have independent coverage. An error fallback
cannot replace missing success patterns or catch checked overflow.
A `try` or `fail =>` in an arm uses the enclosing function's failure channel.
Error fields survive propagation into a wider declared union. To handle
errors with fields, use `match`. The tag-only `handle` and `export_result`
forms cannot expose those fields.

## Representation and boundaries

A closed type requires a unique root declaration and distinct members.
Supported field types are `Bool`, `Int32`, `UInt64`, `UInt32` in its borrowed
scope and other closed enums. Field names must be unique within each variant.
Layouts may refer forward and must be acyclic. The compiler allows up to
32 levels including the outer enum and 64 payload words, counting each
nested tag and the widest combination of fields. Coverage analysis has a
separate limit of 100,000 steps, counting recursive calls and rows inspected.
Exceeding a limit rejects compilation.

Unit-only roots use private 32-bit tags. Roots with payloads use a common
private array of 64-bit words with the tag first and inactive storage zeroed.
Nested values carry their own tag and space for their widest variant. Dispatch
checks enclosing tags before testing or binding fields. The compiler records
the subject, arm order, tests, slots and guards. It replays the plan against
the source tree and resolved callee before emission. Changing a nested enum
rechecks consumers even in a reused compile session.

This scope covers isolated experimental `.adm` roots, scalar helpers and
hosted exports. Private enum values cannot cross the public C ABI. Generic
call graphs, cross-file sum types, recursive storage, view fields and
destructuring unrelated objects are outside this scope. Primitive failure
channels keep their existing handling forms.

## Verification

Use the repository's pinned Crystal and a verified native toolchain manifest.

```sh
crystal spec spec/frontend/adamas_match_spec.cr spec/frontend/adamas_payload_match_spec.cr \
  spec/native/match_refusal_spec.cr spec/native/match_pattern_plan_spec.cr \
  spec/native/match_borrowed_spec.cr spec/native/product_compatibility_spec.cr
```

The product checks run executables and C clients in debug and release.
Refusals check source diagnostics and the absence of published artifacts.
The scalar-tree tests substitute outer and sibling slots in guards and bodies.
Compare the complete results of `scripts/run_whole_ast_differential.py` to
the parent revision when changing the parser.
