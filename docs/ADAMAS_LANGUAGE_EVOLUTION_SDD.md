# Adamas Language Evolution Frontier SDD

**Status.** P1 selects the source profile per unit. P2 implements `in` and
`not in` for scalar membership in the experimental profile. P3 parses the
shared single-selector predicate, the experimental all-of list, and
experimental `and` and `or`.
These forms compose with bounded closed-union flow in HIR. G1 implements
internal scalar applicability. G2 exposes explicit type binders in the
experimental profile, with scalar execution and source-owned Array and
callback restrictions. G3 checks invariant Array inputs with typed argument
facts and explains a failed subtype obligation with both authored spans.
[G4a](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4a-rigid-scalar-composition)
checks explicit scalar generic bodies under rigid formal types.
[G4b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4b-contextual-literals)
checks literal arguments and invariant result context in the local matcher.
[G4c](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4c-contextual-callbacks)
checks unary callback chains and their local lifetime and effect obligations.
[G4d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4d-named-constraints)
checks named constraints against direct implementing owners in local HIR.
[G5](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g5-private-declaration-inference)
infers the signature of a private parameter forwarder from its body.
[G6a](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6a-staticarray-specializations)
checks concrete static array keys and specializes scheduled value structs.
[G6b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6b-exported-generic-value-structs)
exports generic value structs in the scheduled module profile.
[G6c](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6c-move-only-generic-structs)
checks moves, lexical loans and cleanup for a generic struct owning
one buffer in an allocating, single-file hosted program.
[G6d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6d-multiple-owners-and-field-moves)
adds direct reads, independent field moves and reverse cleanup of
partially initialized structures.
[G6e](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6e-inferred-loan-ends)
allows reusing storage after the last use of every relevant slice or
struct loan in the scheduled profile.
[G6f](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6f-conditional-moves-and-drop-at-joins)
checks ownership per leaf after conditional moves. Only continuing
paths determine which fields can still be used.
[G6g](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6g-ownership-across-loops-and-scopes)
admits transfers inside loops and nested task scopes. Check ownership at
every repeat, break, normal scope exit and cancellation.
[G6h](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6h-reinitializing-a-moved-field)
allows initializing an empty owning field by move or successful
allocation. A repeat must restore the entry state of each field.
[G6i](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6i-reinitializing-an-owning-subtree)
restores an entire nested owning field after a partial move. The new
value must be complete before the remaining old fields drop in reverse
registration order.
[G6j](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6j-reinitializing-a-local-owning-structure)
applies the same rule to a local or worker parameter after a whole
or partial move or release. The binding keeps its original scope.
[G6k](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6k-whole-structure-initialization-after-conditional-moves)
admits a single whole replacement after an `if` or `match` when each
continuing path has surrendered at least one field. Conditional fields
remain unavailable for direct access.
[G6l](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6l-conditional-restoration-of-nested-structures)
allows the same repair inside a nested structure when every path has
a vacancy inside that structure and every ancestor remains available.
[G6m](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6m-last-uses-in-nested-loops)
lets a loan end before a nested loop whose jumps cannot repeat the
last read. A real repeat still protects the original storage.
[G6n](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6n-loans-under-shadowing)
lets a match arm or block parameter reuse the name of a dead loan.
A later use of the outer binding still prevents early storage reuse.
[G6o](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6o-last-uses-across-task-scope-exits)
allows a refill before a nested scope returns or breaks out of a loop
when no jump or cancellation can reach another read.
[G6p](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6p-reachable-loan-uses)
ignores reads in dead tails and provably unselected branches. Every
operand that may run still protects its loan.
[G6q](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6q-known-local-values-in-loan-analysis)
propagates known local flags and integer selectors through copies and
agreeing continuations. A possible change on a repeat, a cancellation
or a different incoming path keeps the read reachable.
[G6r](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6r-branch-facts-in-loan-analysis)
uses the selected edge of a condition to bound later reads. Inside
`if x > 10`, a test for `x < 5` cannot keep a view live unless
something can change `x` first.
[G6s](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6s-relations-between-locals)
also rules out `limit <= x` inside `if x < limit`. Reassigning either
local invalidates that conclusion. A copy keeps its own value.
[G6t](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6t-stored-boolean-origins)
preserves the same proof through a local flag such as `small = x < limit`.
After a write to `x`, the flag still describes the earlier comparison.
The result annotation guard rejects a separated
`or` immediately after the result type on the same line in this profile.
The formatter API canonicalizes Boolean operator spellings in this profile.
The native scalar path implements short-circuit Boolean operators and
prefix `!` for `Bool`, prefix `unless` with two value arms, and the
hosted scalar C export with `Int32` and checked `UInt64`. A borrowed
byte export adds a read-only bounded view, distinct offsets and counts,
and a `UInt32` transport result. The native frame export uses the same
input with a fixed C result layout and a closed status type.
Native typed failures support finite error sets, propagation and recovery
at the program root. Hosted code can map named errors to C statuses.
The borrowed byte reader and the frame decoder use this same channel.
The remaining proposals come from the November 28,
2026 discussion and design reviews. Each slice needs separate evidence. See the
[current capability inventory](../FEATURES.md)
and the [implementation plan](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md)
for entry points, stage dependencies, and executable falsifiers.

## Language profile and compatibility

The [language design](ADAMAS_LANGUAGE_DESIGN_SDD.md#construct-decisions)
selects the target forms, including choices among the alternatives below.
See the [migration plan](ADAMAS_LANGUAGE_DESIGN_SDD.md#bootstrap-by-successive-replacement)
for the separate compiler-source requirements.

The Adamas source extension is `.adm`. Code should read like structured
English. Keep explicit block structure with forms such as `def`, `if`,
and `end`, and remove repetition where the compiler can recover the same fact
unambiguously. Prefer words for logical and type relations. Keep a visible
distinction between a local and instance storage.

Simplicity, elegance, expressiveness, and reliability reinforce one another
when a concise form follows a reusable rule. Check a new form against a
plain reference program. Compare its result, chosen calls, observable
evaluation order, and cleanup where applicable. Pair the positive with a
nearby invalid program that has an actionable source diagnostic.

The base profile targets pinned Crystal 1.21.1. P1 selects the experimental
profile for a local `.adm` root with `--experimental-adamas`.
Explicit [module imports](#modules-and-mixed-profile-calls) preserve that profile.
The captured unit and its parse carry that profile alongside the exact
source revision and syntax arena. Local `.cr` units and authenticated pinned
dependencies use the base profile. The compiler refuses mixed local requires
at this boundary. The base candidate wire rejects experimental parses.

The profiles share the existing grammar. Adamas forms should share parser
productions and downstream representations wherever
their contracts agree. Admit familiar Crystal spellings in `.adm` when
they have one unambiguous meaning.

Freeze an extension-off differential corpus before changing shared grammar
or semantic rules. Compare acceptance, tree shape, diagnostics, and executable
behavior at their existing gates. Include collisions with current identifiers,
newline binding, and unchanged Crystal programs with the experimental profile
enabled. The [bootstrap SDD](BOOTSTRAP_SDD.md#compatibility-versus-bootstrap-evidence)
owns the base-language and stdlib gate. Compiler sources must remain readable
by `S0` until a separate stage-zero-readable path passes its gate.

### Canonical formatting

The first `.adm` formatter canonicalizes parsed Boolean operator nodes to
`and` and `or` where expression boundaries make the grouping clear. Keep
symbols exposed in a bare command argument, a ternary operand, the value
of a compound assignment, or a range endpoint. This covers the ungrouped
Boolean chain in that position. Group the Boolean expression itself or
one of its operands to permit the rewrite, as in `flag ||= (a and b)`.

Ruby binds its Boolean words more weakly than their symbolic counterparts.
The same source can therefore suggest a different owner for a Boolean
operation. The surrounding syntax determines the formatting rule. [Ruby precedence](https://docs.ruby-lang.org/en/4.0/syntax/precedence_rdoc.html)

| Context | Precedence rationale |
| --- | --- |
| Bare command argument | Ruby reads `puts a and b` as `(puts a) and b`. In `.adm`, `puts(a and b)` makes the argument boundary explicit. |
| Ternary `? :` | Ruby reads `a and b ? x : y` as `a and (b ? x : y)` and `a ? x : b or c` as `(a ? x : b) or c`. Adamas puts the logic inside the corresponding operand. |
| Compound assignment | Ruby reads `flag \|\|= a and b` as `(flag \|\|= a) and b`, so the write can occur before the conjunction. The same precedence applies to arithmetic compound operators. |
| Range `..` or `...` | `false&&true..false` creates a range in Ruby. Its word spelling returns `false`. A Boolean expression can supply an endpoint. |
| Plain `=` | The Boolean value in `y = a and b` follows Python's assignment grouping in `.adm`. Plain assignment values normalize. [Python assignments](https://docs.python.org/3.14/reference/simple_stmts.html#assignment-statements) |
| Modifier `rescue` | The parser reports unsupported syntax. Qualify its operand grouping before admitting the modifier. |
| `defined?` and standalone `not` | These spellings have identifier roles in the current grammar. If either becomes an operator, check its binding relative to both Boolean tiers. |

A future opt-in style diagnostic can suggest grouping an authored bare
command argument after checking its owner. It points to the word operator
and preserves the existing parse.

The formatter changes the operator token and inserts a separator
where a word needs one. It keeps comments, line endings, grouping, and
the roles of names and calls. It returns a new revision only when the
entire input and candidate parse in the selected profile, the candidate
preserves the syntax tree and binding roles, and another pass would
produce the same bytes. A refused input or a candidate that fails a
check retains the original revision. A command that exposes this
formatter needs to report the refused rewrite and its reason separately
from an already formatted file.

Qualify the Array rule separately. Prefer `of` for the outer application
in admitted G2 input restrictions and parentheses inside it. For
example, normalize `Array(Array(type Item))` to
`Array of Array(type Item)`, preserving the declaration of `Item`. Apply
the same rule to references to an already bound formal. Ordinary parameter
and result types still use `Array(...)` where the word form is unavailable.

Use the same outer Array spelling in G3 diagnostic text, such as
`Array of Dog` and `Array of Array(Dog)`. When the shared type form
admits a union argument, the common renderer must group it, as in
`Array of (Dog | Cat)`. Check that it reparses as an Array application
whose element is the union.

Qualify future rewrites by reparsing in the same profile. Preserve grouping,
binding, block attachment and comments, and require byte-for-byte idempotence.
Compare effect traces where a rewrite can affect evaluation order.
[Formatter gates](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#canonical-formatting).

### Modules and mixed-profile calls

In [Step 69](FRONTIER_SDD.md#multi-file-adamas-modules), each `.adm` file
is a module. At file scope, `import "./digits"` brings the typed `export def`
functions of `digits.adm` into the importing file. Both keywords are
contextual. Separate `import` and its plain string, or `export` and `def`,
by horizontal whitespace. Ordinary `def` stays file-private. A root `fun`
declares the C entry. Calls in a dependency use its own scope, so a second
import is needed to use a transitive dependency directly. The compiler
checks the whole graph together. There are no aliases, implicit re-exports,
dependency initializers or overloads in this first scalar implementation.

[Step 70](FRONTIER_SDD.md#borrowed-slices-across-modules) applies the same
lookup rules to borrowed byte inputs. A scheduled root may import
synchronous `def` helpers with at least one `Slice(UInt8)` parameter.
Each helper body is available to the compiler, including private callees.
The caller owns the input for the entire call. A helper returns a
self-contained value and cannot retain a view or start a task.

[Step 71](FRONTIER_SDD.md#exported-value-types-and-errors) adds
`export struct`, `export enum`, `export alias` and synchronous `export def`
with `fails`. Direct callers must see the declarations named in the
signature. Aliases preserve identity. A module can use private types
internally but cannot expose them through a public signature or layout.
Place imports before imported variant constructors. Value-module helpers
can also take ordinary values without a borrowed input.
[Step 102](FRONTIER_SDD.md#exported-generic-value-structs) extends this
boundary to explicit applications such as `Batch(Int32, 2)`. The compiler
checks the template in its defining file and the actuals in the caller.

[Step 72](FRONTIER_SDD.md#exported-async-workers) adds file-level
`export async def`. A direct importer calls it inside a task scope using
the same syntax as a local async worker. A descriptor moves to a child
at launch. A borrowed slice cannot move with it. The declaration and
its body are checked in the exporting file, including private calls.
The caller must import the declarations named in the signature.

Start future mixed imports from `.adm` to `.cr` with an explicit, concrete,
typed export. Resolve the call from the interface visible in the importing
module. The selected declaration's body and default expressions use its own
profile, including Crystal's lookup in the captured legacy source closure.
Track changes to that closure when they affect an imported body's meaning.
Direct legacy generic instantiation and cross-profile macro expansion need
separate designs. For macros, specify the grammar owner and the visibility
at definition and call sites before admitting expansion across the boundary.

An Adamas extension contributes candidates in the scope that explicitly
imports it. A transitive dependency alone grants no extension visibility.
Reopening an imported type from `.adm` is outside this slice. Keep the
selection for a well-typed call stable under an unrelated import. Test that
case beside an explicit candidate-set change and compare clean and warm
results. In a Crystal 1.21.1 control, adding a `require` with `decode(Int32)`
switched the overload chosen by an unchanged legacy `read_frame`, even when
the two imports were reversed. The
[semantic SDD](SEMANTIC_SDD.md#namespaces-lookup-and-calls) owns the legacy
lookup and its dependency rules.

## Scalar membership

In a local `.adm` root compiled with `--experimental-adamas`,
`a in (1...10)` tests `1 <= a` and `a < 10`. `a in [1, 3, 5]` tests
equality with any of the entries. The left expression must produce `Int32`.
Bounds and entries use signed `Int32` literals in the existing scalar
spellings. Equal or descending bounds produce `false`. The parser preserves
both authored operands. Lowering emits a `Bool` from one evaluation of the
left expression and signed comparisons against the constants. A list uses
scalar comparisons directly, without materializing an array.

The `in` marker shares a line with the end of its left operand and the
opening delimiter of its right operand. Inside the delimiters the ordinary
grouping, range, and array trivia rules apply. Arithmetic and symbolic
comparisons bind inside the left operand. Membership binds tighter than
`&&` and `||`. A comparison of the resulting `Bool` requires explicit
parentheses around the membership expression. The case parser reserves
`in` while it parses the subject and at the arm boundary. Existing
`case … in` refusals remain in effect in both profiles.

Guard-only forms include unparenthesized, inclusive and open ranges, empty
or typed lists, nonconstant or mixed-type bounds and entries, chained
membership, and collection operands. Custom equality needs its own
contract. Future collection membership must preserve the operand's traversal
position. A consuming search on a one-shot iterator requires an explicit
call. See the [P2 verification](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#p2-scalar-membership).

### Negated membership

The experimental profile uses `a not in (1...10)` and `a not in [1, 3]`
for the complement of the corresponding scalar membership test. The
left expression and literal operands follow the `in` contract. The
result is `Bool`, with one evaluation of the left expression. Equal
or descending bounds give `true` for negated membership.

`not in` occupies the membership tier. Arithmetic and comparisons bind
inside its left operand. Both spellings of conjunction and disjunction
bind outside it. Direct chains of either spelling are refused. Grouping
the first relation satisfies the grammar, and the scalar type check
still requires an `Int32` left operand.

A space or tab separates the end of the left operand from `not`, and
separates `not` from `in`. The end of the left operand, both words, and
the opening delimiter share one line. The pair takes precedence over a
bare command argument at that position. `not` retains its ordinary
identifier roles in declarations, local reads, and calls. The case subject
reserves the membership tier for both forms.

One `Membership` node owns the two operands. The negated form carries
the `not in` tag, which the tree and scalar IR check against the authored
words. Its native lowering complements the result of the existing
membership comparisons. Crystal profile and frozen wire admission follow
the existing membership guards. Standalone word negation remains a
separate candidate.
[Implementation and checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#negated-membership).

## Ordered comparison chains

Opted-in `.adm` inherits ordered comparison chains from the shared Crystal
grammar. In the bounded native scalar path, `1 < x <= 10` tests adjacent
`Int32` pairs from left to right. A call in the middle is evaluated once.
A false pair skips later operands. For an `Int32` local, `1 <= x < 10` and
`x in (1...10)` test the same bounds.

Formatting preserves the comparisons and their operands. Rewriting
separate comparisons into a chain could change the number of calls or
the method selected by a comparison.

In the typed native call graph, a comparison currently requires a direct
`>` with two operands. The [native regression](../spec/native/native_slice_spec.cr)
exercises the opted-in scalar path in debug and release. See the
[comparison contract](COMPARISON_NORMALIZATION_SDD.md) for the admitted
operator and operand forms.

## Word conjunction and disjunction

In the opted-in `.adm` profile, infix `and` and `or` spell conjunction
and disjunction at the existing `&&` and `||` precedence tiers. The
spellings can mix. Each tier associates to the left. Comparisons and
membership bind tighter than conjunction, which binds tighter than
disjunction. For example, `ready or n in [1, 3] and value.responds_to? [:fly, :land]`
has the same operand structure as the expression with `||` and `&&`.

The exact word follows the consumed left operand on the same line after
a space or tab. Space, tab, LF, or CRLF follows the word. The existing
logical continuation accepts complete comments and line breaks before
the right operand. In this infix position the word takes precedence over
a bare command argument of the left operand. `ready and available` is a
conjunction and `ready and(false)` keeps its command-call form. Local
names, definitions, and receiver calls retain their ordinary name roles.
The shared lexer and the Crystal profile retain their existing grammar.

The parser and public syntax tree use the existing `And` and `Or` nodes
with both source operands. Publication checks the contextual token and
its profile. The bounded selector-refinement checker enters the right
operand of `and` with the true alternatives and of `or` with the false
alternatives.

In the opted-in native scalar path, both operands and the result have
type `Bool`. The compiler checks both operands before emission. Evaluate
the left operand once. Evaluate the right operand once after a true
left operand of `and` or a false left operand of `or`. A skipped
operand has no runtime effects. A right operand may write an existing
local of the same type. Introducing a local there requires a future
definite-initialization rule because evaluation is conditional. These
rules apply to the symbolic forms, including within hosted root `fun`
bodies and their scalar helpers.

Frozen wire admission and broader native operands require separate
gates. Word negation, logical compound assignments, and logical
operators in types need their own grammar rules.
See the
[verification and refresh conditions](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#word-conjunction-and-disjunction).

### Native Boolean negation

In opted-in scalar code, prefix `!` evaluates one `Bool` operand and
returns its inverse. Prefix `unless condition ... else ... end` evaluates
its `Bool` condition once. It selects the first arm on false and the
`else` arm on true. Only the selected arm runs. Both arms ordinarily
produce the same supported scalar type. Hosted scalar C libraries also
support mixed `Int32` and `Bool` arms under the
[private local union contract](OPTIMIZATION_SDD.md#native-baseline-and-entry-gate).

The shared parser keeps the existing grammatical role of `not` as a
name. Postfix `unless` and one-armed `unless` require separate native
admission. The Crystal profile retains its previous native boundaries.
[Native Boolean negation checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#native-boolean-negation).

### Definition result type boundary

In opted-in `.adm`, a separated `or` immediately after a definition's
result type on the same line is a syntax error. The diagnostic points
at `or` and directs the author to `|` for a type union or a statement separator
for a call in the body. Separation uses the same byte boundary as word
logic. A newline or semicolon before the call opens the body. Adjacent
`or(...)` retains its call form where the underlying grammar admits it.
The rule applies to colon annotations and the admitted G2 result arrow.
The Crystal control accepts the same-line call. Word type unions require
a separate grammar decision.
[Result boundary checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#definition-result-type-boundary).

## Syntax and refinement candidates

| Candidate | Proposed first scope and falsifier |
|---|---|
| Bare selector name | `obj.responds_to? fly` can reuse the single-selector refinement if its lexical boundary is unambiguous. The experimental [all-of list](#all-of-selector-list) already accepts literal symbols. |
| English relations | `not`, `is`, `is not`, `Array of Item`, and `Bird or Fish`. Study `T and U` for intersecting type requirements, `extends` for inheritance, and `implements` for contracts. Pin truthiness, type versus value context and the binding of forms such as `not x in (1...10)` and `Stack of Int32.new` before admitting a spelling. |
| Eager comprehensions | `[x * x for x in xs if x > 0]` and `{x.id => x.name for x in xs if x.active?}` are design sketches. Define scope, iteration order, filters, empty result typing and duplicate keys before lowering. Use an effect trace and duplicate-key fixture to discriminate semantics. Nested clauses are a follow-up. |
| Lazy generators | `(x * x for x in xs if x > 0)` sketches pull-based iteration. Define creation, suspension, captures and cleanup. Consume just the first element to test that later bodies stay unexecuted. Test early drop and capture lifetime before accepting the feature. |

### Selector predicate syntax

Both profiles parse `value.responds_to?(:fly)` and `value.responds_to? :fly`
for an explicit receiver and one ASCII identifier symbol. The
`RespondsToPredicate` node owns the full expression span and two children,
the receiver and the authored symbol. Parentheses must start immediately
after the predicate name. The bare symbol must follow on the same line
after a space or tab. Receiver chaining follows the shared postfix grammar.

The [all-of list](#all-of-selector-list) uses the same predicate node in the
experimental profile. Bare names, implicit receivers, receiver shorthand,
and quoted, operator, and non-ASCII symbols remain guard-only.
[Selector refinement](#selector-refinement) has a bounded HIR entry point.
Native execution needs its own gate. Frozen V4/V5 candidate projection
refuses this predicate. See the
[P3 checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#p3-selector-refinement-and-the-remaining-english-relations).

### Selector refinement

`ProjectSelectorRefinement.check` checks one root function against its
declared parameters and `Int32` or `Bool` result. It uses the exact HIR source
snapshot. The receiver alternatives are concrete project structs in that
unit. Each has one declaration and the implicit pinned `Struct` parent.
A complete declaration inventory and the checked pin catalog bound the
lookup. Prelude names, reopens of prelude types, explicit inheritance on
receiver types, and unresolved declaration effects trigger refusal.
Called method bodies and native execution need their own gates.

The shared Crystal predicate tests whether a method name exists, including
private declarations. An explicit-receiver call independently checks
visibility and applies the argument list to each remaining member. The
pinned Crystal control narrows to a struct with private `fly` and rejects
an explicit call to `fly` inside that branch.

An `if` with nonempty `then` and `else` arms propagates the receiver
alternatives to both arms. `&&` supplies its left operand's true state to
its right operand, `||` supplies its false state, and `!` swaps the states.
Assignment replaces the local binding's type set after evaluating the
right-hand side. At a join, each local must
exist on every reachable path to retain a type set, which combines its
possible types across those paths. Calls that pass a block, let a local
binding escape, or otherwise have unmodeled binding effects trigger refusal.

A later call must have an applicable declared signature for each remaining
receiver type. A refusal identifies the failing alternative at the call
site. The checker accepts ordinary positional calls with explicit primitive
parameter types, plus declared closed-struct results for binding a getter.
Repeating a getter or subscript evaluates a fresh expression. Binding its
result to a local retains the refinement. The Pin control passed with one
getter evaluation and failed when the getter was repeated at the call site.

The [all-of list](#all-of-selector-list) uses the same branch transfer rules.
Future nominal `is` checks can reuse them.
The design review superseded the earlier `exists` spelling and signature
predicate proposals.

### All-of selector list

The experimental `.adm` profile accepts `value.responds_to? [:fly, :land]`
on an explicit receiver. A space or tab separates the predicate name and
opening bracket on the same line. The
operand contains one or more ASCII identifier symbols, in authored
order, with the usual array separators, comments and optional trailing
comma. Repeating a name preserves its span and leaves the result unchanged.
The predicate owns the complete bracketed operand and each symbol span.
The operand supplies selector names directly to HIR. Empty, parenthesized,
typed, nested, splatted and computed operands are refused.

The list uses one branch partition for the receiver. The true state keeps
only types declaring every named selector. The false state keeps all
other types, including types that declare a proper subset. Each call uses
the existing signature check. Reassignment replaces the refined type set.
A selector from the guarded prelude catalog triggers a refusal at its symbol.
The Crystal profile refuses the list, and the existing bare-name, native,
and frozen-wire boundaries apply. See the
[verification and refresh conditions](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#all-of-selector-list).

### Pull iteration and resource lifetime

The first resource-bearing generator yields owned items. Advancing or
closing the cursor leaves a saved item valid and preserves its contents.
A view into reusable cursor storage needs a separate borrow contract. In
the Pin control, a saved slice read `42` and then `99` after overwriting the
shared buffer.

Distinguish an item with value `nil`, exhaustion, and a producer error in
the pull protocol. Crystal's `Iterator::Stop` gives a control for item versus
exhaustion. The scope that takes ownership of a cursor takes its close
obligation. The owner retains that obligation when lending a cursor.

#### Failure on closing an owned frame cursor

For the first synchronous, exclusively owned cursor, exhaustion, `break`,
return, and operation failure run the same completion operation. It attempts
close once before exposing the final outcome. A failed close leaves physical
release unconfirmed and makes the cursor terminal. Retry, aliased use and
concurrent or reentrant pulls need separate admission rules.

| Work or requested exit | Close succeeds | Close fails with `C` |
|---|---|---|
| Exhaustion or otherwise successful exit | Report `End` or complete the requested exit. | Report `C` as the primary failure before announcing success. |
| Read or processing fails with `E` | Report `E` as the primary failure. | Report `E` as the primary failure and expose `C` in a structured cleanup field. |

Record the terminal pull outcome and the close outcome on the cursor. If the
owner still holds the handle, another pull returns the recorded `End` or
failure, and another close returns the recorded close outcome. Repeating
either operation has no read or close effect. Explicit close records `End`
on success or the close error on failure. When the enclosing operation
exits after explicit close, combine its own work outcome with the recorded
close outcome. Report the cleanup failure once and preserve the cursor's
recorded terminal outcome. An owned frame yielded earlier remains usable
with its original contents.

In the pinned Crystal control (`73ea5c2b1bc3`), independent read and
`ensure` failures both ran in debug and release. When both failed, the
caller received the close fault and its `cause` was empty. The experimental
Adamas typed outcome uses the same failure priority as Java's single-resource
`try`-with-resources. Error type and field names remain illustrative.
[Java Language Specification, §14.20.3.1](https://docs.oracle.com/javase/specs/jls/se25/html/jls-14.html#jls-14.20.3.1)

The [scalar cursor profile](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-cursor-and-fallible-close)
implements this rule for one registered local handle. Its
[hosted test](../spec/native/adamas_frame_cleanup_spec.cr) uses synthetic
operations. The Adamas caller inspects both failures and the C client
receives a primary status. Passing the secondary error through C needs a
versioned representation and a separate ABI witness.

## Lessons from other languages

These cases identify proposed checks for Adamas at the corresponding
implementation slices.

- **Loop bindings.** Go 1.22 moved loop-declared variables to per-iteration
  scope after accidental sharing caused failures, including one reported in
  production. The Go rollout used the declaring module's language version.
  Give each `.adm` iteration a fresh binding for a variable
  introduced by a loop or comprehension. A capture of an outer mutable
  binding continues to refer to that binding. Save three callbacks and
  invoke them after the loop. Require `1, 2, 3` for their iteration values
  and the shared final value for the outer capture. A Crystal 1.21.1 block
  probe produced `1/3, 2/3, 3/3`. [Go's loop scoping change](https://go.dev/blog/loopvar-preview)
- **Absence across a type boundary.** A Go function returning `error` can
  accidentally return a present interface containing a nil error pointer.
  In the first Adamas closed-optional slice, preserve the same `Nil` case
  through widening, storage, and a typed call. A raw nullable pointer
  needs an explicit conversion to a safe optional value. Check that an
  absent receiver skips a conditional call and that a present receiver's
  effects occur even if its method returns `nil`.
  [Go FAQ on nil errors](https://go.dev/doc/faq#nil_error)
- **Default arguments.** Python evaluates a default once at definition,
  so mutating a default list affects later calls. In the proposed `.adm`
  contract, evaluate explicit arguments in authored order, then evaluate
  omitted defaults once per call in parameter order in the declaration's
  scope. A default may use earlier parameters. Test two omitted mutable
  constructor defaults across separate calls, an explicit argument that
  skips the default, and named arguments supplied out of declaration order.
  The bounded Pin probes agreed with this order. [Python's default argument example](https://docs.python.org/3.13/tutorial/controlflow.html#default-argument-values)
- **Evaluation order and grouping.** The C++ evaluation-order proposal uses
  `m[0] = m.size()` to show how operand order can change the value written.
  Pin likewise evaluated receiver, key, then RHS for `bucket()[key()] = delta()`,
  and key, receiver, getter, then RHS for its `+=` counterpart, each followed
  by one write. The traces agreed in debug and release. Specify authored
  evaluation order and deliberate short-circuit omissions for new Adamas
  forms. Resolve the shared-spelling order for effectful indexed compounds
  before admitting that form. Pin's `outer inner { ... }` and
  `outer inner do ... end` also select different block owners, as in Ruby.
  A formatter must preserve each block owner and its call trace.
  [C++ P0145R3](https://www.open-std.org/jtc1/sc22/wg21/docs/papers/2016/p0145r3.pdf),
  [Ruby block arguments](https://docs.ruby-lang.org/en/3.3/syntax/calling_methods_rdoc.html#label-Block+Argument)
- **Boolean word precedence.** When a spelling comes from a familiar
  language, a same-tree rewrite can still suggest a different grouping
  to the reader. The [formatter rules](#canonical-formatting) apply this
  check to Ruby's Boolean words and Python-style assignment.
- **Cost of bad input.** The Swift compiler team measured long searches even
  for an expression with a single invalid overloaded addition. Exercise
  the bounded Adamas solver on both a valid chain and a near-identical chain
  with a bad late operand. Bound diagnostic recovery independently so a
  spelling suggestion cannot dominate checking or change its result. Match
  the primary diagnostic and authored span after a clean build and a warm
  invalid edit. [Swift type checker roadmap](https://forums.swift.org/t/roadmap-for-improving-the-type-checker/82952)
- **Authority over conformance.** Rust's coherence work shows how two
  dependencies can contend for the same type/contract pair, and how adding a
  blanket implementation can break clients. Start Adamas's nominal
  `where` slice with conformance declared by the implementing type's owner.
  Refuse a conflicting or foreign retroactive conformance. Test adding an
  unrelated dependency that attempts to claim the same pair.
  [Rust RFC 1023](https://rust-lang.github.io/rfcs/1023-rebalancing-coherence.html)
- **Evolving a public sum type.** Swift introduced future-case handling for
  enums whose producers may add variants. For the first Adamas
  [`match` slice](ADAMAS_MATCH_SDD.md), the compiler rechecks single-root
  consumers. For public types, treat the closed case set as part of the exported
  interface. Adding a case must recheck an unchanged exhaustive consumer
  and diagnose the missing variant. Extensible cases require an explicit
  fallback contract. Binary library evolution needs separate ABI evidence.
  [Swift SE-0192](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0192-non-exhaustive-enums.md)
- **Bytes and text.** In Python 2, mixing Unicode and bytes could appear to
  work on ASCII data and fail on non-ASCII data. Keep binary input and
  decoded text distinct. Require an explicit decoding operation, specify its
  invalid-input result, and make the units of lengths and offsets visible in
  the API. Exercise ASCII, multibyte UTF-8, and malformed bytes in the hosted
  frame witness when it decodes a text field. [Python 3.0 migration notes](https://docs.python.org/3/whatsnew/3.0.html#text-vs-data-instead-of-unicode-vs-8-bit)
- **Integer overflow.** Rust's defaults expose a debug/release difference
  for ordinary integer addition. Carry the existing checked and explicit
  wrapping distinction into the first `.adm` integer arithmetic. Optimizing
  a build preserves the overflow outcome. Compare the limit case and the
  explicitly wrapping case in debug and release. [Rust integer overflow](https://rust-lang.github.io/book/ch03-02-data-types.html#integer-overflow),
  [Adamas scalar functions](SCALAR_FUNCTIONS_SDD.md)
- **Errors across the C ABI.** Rust introduced a distinct unwind ABI after
  wrappers for C libraries had to account for language unwinding. In the
  first hosted Adamas witness, carry expected decode failures as C status
  values. Establish a no-unwind contract for that boundary. Qualify
  cross-language unwinding separately if needed.
  [Rust RFC 2945](https://rust-lang.github.io/rfcs/2945-c-unwind-abi)

## Local inference and container types

The [local generic inference SDD](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md)
specifies three ways to produce one generic signature representation.
Derive a bounded private signature such as `identity(value)`, introduce a
formal explicitly with `type T`, or add a named requirement such as
`where T is Comparable`. Each candidate and call gets its own bindings.
Fix `T` from a known invariant `Array of Animal` before checking an
argument of type `Dog`. Conflicting bare inputs require a diagnostic
or a more explicit signature. Cache only completed, authenticated results.

[G1](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g1-solve-a-local-scalar-call-in-the-cold-lane)
exercises the internal scalar matcher with pending argument facts. It shares
the complete-input Crystal matcher. [G2](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g2-qualify-the-explicit-adamas-binder)
uses that matcher for `def identity(value: type T) -> T` in an opted-in
`.adm` root. The first slice binds the formals from positional
`Int32` and `Bool` arguments. G4a accepts a parameter or nested direct
generic calls projecting the declared result formal. Uncalled eligible
declarations also undergo the symbolic check in the selected root graph.
The graph reuses a specialization for
repeated calls with the same checked types. The source profile also
admits `Array of type Item`, `Array(Item)`, and `Item -> type Result`
in explicit input restrictions. Those declarations retain their ordered
formal handles. This is source syntax for root Adamas `def` signatures.
The native executable call graph specializes bare scalar binders. It covers
a direct root call such as `id(7_i32)` and a call inside a reached wrapper
such as `def answer(x : ::Int32) : ::Int32`. The wrapper with unqualified
scalar types selects concrete lowering and gets a refusal at the generic
call. Refusals for this call and for mixed signatures show a qualified graph
entry with both a parameter and a result. Concrete graph
parameters require builtin `::Int32`. A concrete graph result may use
builtin `::Int32` or `::Bool`. Generic calls can specialize for `Int32`
and `Bool`, and the executable's final expression must produce `Int32`.
The qualified entry signature keeps graph selection explicit while the two
paths support different bodies, including recursive calls on the concrete
path. A bare name that resolves to a unique zero-parameter graph function
with a qualified builtin result gets a diagnostic at the call suggesting
`answer()`. The hint uses captured lexical and macro lookup facts. Before
concrete fallback, the compiler checks bare root calls in source order.
The suggestion identifies the required call form. The parenthesized call,
its enclosing expression, and the executable result must pass the selected
native graph checks. The hosted C library path requires concrete signatures
for its export and helpers.
Root `fun` reports unsupported binder, callback arrow, and `of` type
notation at the authored marker. It uses `:` to introduce the result type.
[G3](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g3-bind-invariant-applications-and-check-subtyping)
checks nested invariant Array applications and bounded root-class
assignability on already-typed HIR facts. The result retains the fixed
formal, the failed subtype obligation, and both authored argument spans.
G4b allows adjacent `[]` in Adamas expressions and `-> Array(T)` in
explicit generic signatures. A source-owned literal and the known types
of its siblings can solve a local call in either argument order. Only
an invariant declared result can supply a missing equality. Bare result
context checks assignability after solving the inputs. The native graph
can distinguish unsupported bindings from a bad literal on a direct call.
G4c allows `->(v) { v > n }` when a direct callback input fixes the type
of `v`. A capture of `n` requires a live scalar parameter in the caller.
The local matcher verifies the callee's unique synchronous `.call` and
checks allocation sites against the caller's `no alloc` marker. Container
lowering and native callback execution require separate evidence.
G4d binds `where T is Comparable` to an abstract root class. A generic
body can select a declared member and a root predicate on the bound.
Its concrete owner supplies an exact implementation for the member.
A more specific ordinary overload cannot change the declaration's
selection. Native constrained calls remain unsupported.

G5 accepts a single untyped parameter of an explicitly private root
method in an isolated Adamas file. A direct read or a single final
`return` of that parameter determines `T -> T` before any call. The
scalar graph can demand both `Int32` and `Bool` instances. Any operation
on the value needs explicit annotations. Ordinary module-local functions
and exported APIs retain their existing signature rules.

Closed-union refinement comes before open `Object` lookup and storage.
The typed-IR, ownership and representation contracts for containers use
the [semantic](SEMANTIC_SDD.md), [memory](MEMORY_SDD.md) and
[layout](LAYOUT_ABI_SDD.md) SDDs.

## Views, arrays and cost contracts

The fallible read and `?.` are
implemented as [described below](#concrete-error-sets-and-recovery), and
[Int32 array fields](OPTIMIZATION_SDD.md) exist for Crystal sources only.
A first take with a remainder is implemented as described in the next
section, under the provisional name `take_u16_be`. The hosted decoder
also exercises the [checked allocation contract](#a-checked-allocation-contract).

### A prefix and its remainder

The first [frame decoder](../spec/native/fixtures/hosted_native_frame/legacy_header.adm)
stated the header width as the constant `header_size` and implied it again
through the offset and width of its last read. Nothing related the two. If
the constant is 3 instead of 4, that decoder accepts two truncated frames.

| Input bytes | Required status | With the wrong constant | Reported by a fallible read |
| --- | --- | --- | --- |
| `00 07 00` | `TruncatedHeader` | `Ok` with `(7, 0)`, because the last read returns its fallback | Yes |
| `00 07 00 01` | `TruncatedPayload` | `Ok` with `(7, 1)`, because one byte seems available | No, every read is in bounds |

A changed copy of the decoder produced the first result in debug and
release. The second follows from the source and still needs a run.
Replacing the fallback read therefore closes only half of the fault.
With an offset the author still writes the width of the last read by hand.
The [current decoder](../spec/native/fixtures/hosted_native_frame/frame.adm)
takes both fields and compares the payload size with the remainder. No
header width appears in it.

One operation should return both the value and the unread remainder, or fail
without changing any position. Take the available payload extent from that
remainder. There are three candidate shapes.

| Shape | Advantage | Cost |
| --- | --- | --- |
| A typed read returns its value and the remaining view | The read states its own width, so no constant is needed | A call needs two results, which the native lane does not have |
| A cursor advances with each read | One result per call | The position is mutable state. Define what an alias of the cursor sees and that a failed read does not move it |
| A declared header layout is read at once | One declaration gives widths, order and endianness | Depends on the wire layout candidate [below](#additional-design-candidates) |

A split by a byte count is weaker. A wrong count makes the decoder refuse
valid frames, although it cannot accept a truncated one when all header
reads use the prefix and the payload check uses the remainder.

The first shape is implemented for one read of a hosted function.

```adamas
kind, after_kind = try bytes.take_u16_be(FrameError::TruncatedHeader)
payload_size, payload = try after_kind.take_u16_be(FrameError::TruncatedHeader)
```

Two local slots carry the value and the remainder, and a failed take writes
neither. No shape is sufficient
alone, because older views stay in scope. A payload check against the view
from before the last read, or against the original input, accepts
`00 07 00 01` again. A take therefore ends the use of the name it is called
on, unless the remainder is assigned back to that name.

- A take is a statement of the function body or of a loop body, and not the
  last one of the function. It is refused in a conditional arm and in the
  right operand of `and` or `or`.
- Every later read of the consumed name is refused, also inside arms and
  loops. The take runs before all of them, so source order decides. The
  failure exit of `try` leaves the function and adds no path back to the name.
- A hosted call has one input, so every other name of that input ends with
  the first take, including a copy and a second view parameter. Replace this
  rule before a second independent view source is admitted.
- The remainder of the input needs a new local name. A take of a remainder can
  assign the rest back to its own name, as in the loop below. That name then
  always holds the unread bytes, whichever path ran. A take in a loop must
  have this form. The value can be `_`. Outside a loop, so can the remainder.
- A remainder supports only `size` and a take. It cannot be passed to a
  helper or returned.

```adamas
while rest.size > ByteCount.new(0_u64)
  kind, rest = try rest.take_u16_be(ReadError::Truncated)
  value, rest = try rest.take_u16_be(ReadError::Truncated)
end
```

Both value names must exist before the loop. A remainder is never null, so
only a take of the input checks the pointer.

A byte count saved before the take can still be compared by mistake. The C
control requires that both inputs from the table are refused with the C
output unchanged.

### Positions inside a subview

An offset saved before the header must not select a payload byte in the
remainder. In the first version a remainder offers only its size and takes,
so no offset can reach it. This leaves two designs open.

| Offsets in a subview | Advantage | Cost |
| --- | --- | --- |
| Start at zero | Helpers work on any view, and a copied or joined buffer keeps its meaning | The parser state must hold the input position for diagnostics. An old offset would silently select another byte |
| Stay relative to the original input | An old offset fails, or names the same byte | Every view carries a start. Measure this after optimization |

The first design fits Crystal, which numbers the elements of a `Slice` from
zero. Neither design detects an offset taken from another input. That
offset is checked against the bounds only, so it can select a wrong byte
inside the view. Decide this when a remainder needs reads at an offset.

### Arrays and element views

- **Layout.** Element stride, alignment and extent arithmetic come from the
  [layout facts](LAYOUT_ABI_SDD.md). Check the extent multiplication before
  an allocation or an address calculation.
- **Bounds.** An index outside the array has the same outcome in debug and
  release. The native lane has no exceptions, so its first slice traps.
- **Negative index.** Crystal counts a negative index from the end, so
  `items[i - 1]` with `i = 0` reads the last element. The language owner
  chose to keep this in `.adm` only for a literal such as `items[-1]`. A
  computed negative index is out of bounds there. A `.cr` file keeps the
  Crystal rule. Computed indexes from the end can be added later if a safe
  form is shown.
- **Changes under a live view.** Appending can move the buffer while a view
  still points to the old one. Under the collector the view then reads stale
  elements. With counted or stack buffers it would read released memory.
  Removing and appending within the capacity replaces elements in place. An
  element write is safe for memory but can change data that was already
  checked. Retaining the buffer solves only its lifetime.
- **Other references.** Refusing changes through one name is not enough. After
  `b = a`, a call through `b` changes the array under a view taken from `a`.
  Refuse a change through any local reference to the array while the view is
  live, and refuse the view if the array has escaped. The alternative is a
  growable `.adm` array with a single owner, which changes what `b = a` means.
  Decide this before admitting views over growable arrays.
- **Removed checks.** Remove a bounds check only with a proof for that
  access. Keep the order of a failing check and the writes before it.
  Compare indexed loops and element iteration with safe Rust.

### User contracts

Use [`requires`, `ensures` and `invariant`](ADAMAS_USER_CONTRACTS_SDD.md)
in experimental Adamas to check arguments, successful results, immutable
objects and loop heads. The compiler checks the predicates for purity and
types. Input-dependent checks remain active in debug and release. A
violation traps, while a typed failure skips the success postconditions.

### A checked no-raise contract

Append `no raise` after the result and any `fails E` and `no alloc`
clauses to rule out unwinding through the caller. A typed failure can
still propagate as a value. A trap can still stop the process. The
[no-raise contract](ADAMAS_NO_RAISE_SDD.md) covers concrete scalar
functions, C exports and methods in the closed immutable stack profile.
It has its own roots, proof and diagnostics.

### A checked allocation contract

In a `.adm` file compiled with `--experimental-adamas`, append `no alloc`
to a concrete root `def`, a body-bearing C export `fun` or a public instance
method of a concrete class. Write the result type first, then any root
`fails` clause, then `no alloc` on the same line.
The words remain ordinary identifiers outside this position. The Crystal
profile has no allocation contract.

For [multi-file scalar programs](FRONTIER_SDD.md#multi-file-adamas-modules),
both ordinary `def` and `export def` can carry the contract. The compiler
resolves each call in its defining file and checks private callees even
when they have no annotation. A missing export breaks the proof at the
call site. A heap allocation breaks it at the allocating expression.

```adm
def increment(x : Int32) : Int32
  x + 1
end

def checked(x : Int32) : Int32 fails Int32 no alloc
  if x < 0
    fail => x
  end
  increment(x)
end
```

Writing the promise makes a future change to allocation behavior a build
error. Helpers need no repeated marker. An inferred allocation effect can
change when a helper changes. This contract also leaves other effects
independent. Writing a result to caller-provided storage is compatible
with the allocation check, so the annotation does not imply purity.

The promise covers dynamic allocation by the function and every callee,
including helpers without an annotation. The compiler checks even unused
promises. It checks both sides of a conditional, short-circuited operands,
`match` guards and arms, failure values, recovery and overflow paths before
optimization. An uncalled, unannotated sibling introduces no obligation.
A recursive component passes only when every reachable body passes.
Recursion can still exhaust the stack. This contract permits typed failures
and traps and provides no guarantee about unwinding, termination or stack
size.

[ProjectScalarEffectCheck](../src/adamas_v2/native/project_scalar_effect_check.cr) walks the
resolved scalar bodies by function identity. It admits fixed-size scalar
and variant operations, borrowed byte access, output staging and internal
calls with checked targets. For example, `ByteCount.new` lowers to a scalar
conversion. Unknown operations and unresolved, foreign or indirect calls fail
the check. A separate graph entry can coexist with an unused checked function,
but cannot call through that boundary. Generic specializations remain outside
this contract.

#### Objects local to a root function

```adm
class LocalPair
  def initialize(@left : Int32, @right : Int32)
  end
  def second() : Int32
    @right
  end
end

def pick(x : Int32) : Int32 no alloc
  pair = LocalPair.new(1, x)
  pair.second()
end

pick(42)
```

The [scalar object profile](../src/adamas_v2/native/scalar_stack_object_profile.cr)
checks a single source file with closed class declarations, root functions and
direct calls. Each admitted class has an empty initializer with typed
`Int32`, `Bool`, `UInt32` or `UInt64` field parameters and zero-argument
field readers with the exact declared result types. Each construction must
initialize a fresh, unconditional function local. Its only uses are exact
reader calls. The compiler evaluates the arguments in order and reserves a
separate aligned slot for each field, up to 4096 bytes per invocation.
The count uses one byte for a Boolean, four for either 32-bit integer
and eight for a 64-bit integer. The validated
body exposes this count as `ScalarTree#stack_object_bytes`. No object address
or identity is materialized. LLVM may promote these slots to registers.
The same rules apply to unannotated helpers reached by the declaration
and to local objects inside a checked scalar C export. Object types cannot
cross the C boundary or replace a hosted type such as `BorrowedBytes`.
The receiver determines whether `size()` names a field reader or a byte
view operation. Unused closed classes have no storage cost.
Aliasing, reassignment, escape, initializer effects and builtin class names
fail the [root object checks](../spec/native/no_alloc_root_objects_spec.cr).

#### Objects local to an instance method

```adm
class Cell
  def initialize(@value : ::Int32)
  end
  def read(delta : ::Int32) : ::Int32
    @value + delta
  end
  def local(value : ::Int32) : ::Int32 no alloc
    item = ::Cell.new(value)
    item.read(1)
  end
end

owner = Cell.new(0)
puts(owner.local(41))
```

Use the pinned Crystal source profile and the native instance subset, including
its absolute type names. The [method proof](../src/adamas_v2/native/native_instance_method_frames.cr)
starts at each promised declaration, including unused ones. It binds the exact
typed bodies, classes and target layouts. `NativeInstanceOwnership.contract_frames`
reports each method's own bytes and peak live bytes. Each invocation owns its fresh
objects. Links between them can form cycles. Storing a temporary through a
borrowed receiver, returning a fresh reference, calling a factory that returns
one, and observable finalization prevent this proof. The sum of aligned object
sizes in a method plus the largest live nested call must fit 4096 bytes.
Sequential sibling calls share that allowance. This bound covers object
storage only. The rest of the stack frame and the caller are outside it.

Both modes emit fixed stack storage for the proven methods, including
unannotated allocating callees. Main and unrelated methods can still use
the collector in the same executable. A release optimization that happens
to remove an allocation cannot satisfy the contract. Programs that
combine methods with scalar functions use the rules below. The [method tests](../spec/native/no_alloc_method_spec.cr)
exercise mixed placement, compiler snapshots and the live byte boundary.

#### Mixed calls and scalar fields

```adm
class Reading
  def initialize(@enabled : Bool, @value : Int32)
  end
  def adjusted(delta : Int32) : Int32 no alloc
    if @enabled
      add(@value, delta)
    else
      0
    end
  end
end

def add(x : Int32, y : Int32) : Int32
  x + y
end

def answer(x : Int32) : Int32 no alloc
  reading = Reading.new(true, x)
  reading.adjusted(1)
end

answer(41)
```

The [mixed plan](../src/adamas_v2/native/mixed_stack_plan.cr) binds calls
in both directions to one table of declarations from one experimental
`.adm` file. Each promise is a separate entry point, even if unused.
Replacing `x + y` with `Array(Int32).new` in the unmarked helper rejects
the program with the path `answer -> Reading#adjusted -> add`.

The receiver is a fresh local with immutable scalar fields. The internal
calling convention passes those fields by value in initializer order.
Only the scalar types above can cross a call. Both `Int32` and `::Int32`
spellings are accepted. Distinct classes may use the same method name.
Root-level `puts(Int32)` requires the pinned Crystal profile. A call inside
a checked body cannot use that output binding. Product builds trap on
checked overflow. The scalar test harness reports `OVERFLOW` instead.

Each mixed frame adds its object bytes to the largest live callee path.
The 4096-byte limit counts field storage, excluding ordinary parameters,
compiler temporaries and machine-frame overhead. Mixed recursion, mutable
or reference fields, object arguments or results, class reopening, typed
failure channels and C exports are outside this mixed profile. The existing
standalone profiles retain their own rules.

#### Refusals and revalidation

For example, adding `Array(Int32).new` inside `increment` produces
`NoAllocUnproven` at the constructor with the path `checked -> increment`
and the missing stack placement proof. The compiler publishes no output.
A refusal means the compiler could not establish the promise. It does
not count allocations observed at runtime.

The [publication validator](../src/adamas_v2/native/project_scalar_program.cr)
checks the original source restrictions and reruns the proof on the bodies
used for emission. Changed helpers require a fresh proof. Adding an IR
operation or changing its runtime lowering requires reviewing the admitted
operations and rerunning the [contract tests](../spec/native/no_alloc_contract_spec.cr)
in both modes. The [hosted frame control](../scripts/run_hosted_native_frame_control.py)
also checks the [decoder](../spec/native/fixtures/hosted_native_frame/frame.adm)
as a C and C++ library, rejects undefined symbols in the object and checks
that an object with a deliberately unknown import fails this test. The C
caller and the test harness are outside the exported function's promise.

Placement still matters outside the checked subset. One run of the
[graph benchmark](../tools/benchmarks/graph_lifetime/README.md) measured a
median of 2.1 ns with stack placement and 65.5 ns with elided heap objects.
The stack version also folds to a constant, so these timings cannot isolate
the cost of allocation. The [whole-program placement pass](MEMORY_SDD.md#bounded-method-stack-placement)
can fall back to the collector when a single object escapes or exceeds its
budget. [Per-function placement](MEMORY_SDD.md#per-function-storage-under-no-alloc)
still applies to each checked method in that program.

### Proposed order

1. Byte views with a remainder. The hosted decoder uses the first take.
   Helpers that accept or return a remainder are not implemented.
2. Fixed-size arrays of `Int32` with checked reads and writes in loops.
   Crystal sources have them as object fields.
3. Growable arrays, after the decision about changes under a live view.
4. Extend the checked object subset to more field types and borrowed
   arguments once their lifetimes can be verified across calls.

Safe parsers for binary formats behind a C interface are a suitable first
workload. They need views, typed failures, [`match` over closed variants](ADAMAS_MATCH_SDD.md) and
the allocation contract together, and can be compared with safe Rust on the
same inputs. [Contracts for ownership and thread publication](#additional-design-candidates)
stay prerequisites for any general comparison of safety with Rust.

### Member access after propagation

The language owner chose `?.` as the short form of this access.

```adm
size = read_header(bytes)?.payload_size
size = (try read_header(bytes)).payload_size
```

Both lines have the same meaning. An error leaves the enclosing function
through its failure channel. On success the member is read from the value.
Pinned Crystal does not accept `?.` after a closing parenthesis, so the form
was free there. A `.cr` file keeps refusing it. The `.adm` parser
[implements](#syntax-and-scope) these rules. Native code supports only a few
members after the mark so far.

- The operand is a call that ends with its own closing parenthesis, and `?.`
  follows it without a space. A grouped operand such as `(a ? b() : c())?.x`
  can be admitted later. A chain such as `read()?.header()?.size` propagates
  at each marked call.
- What follows binds as it does after `(try read())`. This covers an index,
  another member and an assignment.
- `read?.size` keeps its meaning as a call of a method named `read?`, and
  `items[i]?.size` keeps the nilable index read. When `read?` does not exist
  and `read` can fail, suggest `read()?.size`.
- The operand must have a failure channel. A nilable value gets a diagnostic
  that names the difference.

Kotlin, Swift, C# and JavaScript use `?.` to skip the access and continue
with an absent value. Here an error exits the function, as with `?` in Rust.
The plan also sketches `obj?.fly` as a
[conditional call](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#remaining-english-relations)
that skips an absent receiver. Give that call another spelling, so that the
reader can tell an exit from a skipped call.

### Open source-level decisions

These need a decision from the language owner. None blocks the first view
operation, whose name can change later.

| Question | Reason to decide |
| --- | --- |
| Should each pair keep both spellings: `->` and `:` for results, `Array of X` and `Array(X)`? | Two spellings cost the reader and the formatter. Some positions admit only one of them today. |
| Should public generic interfaces prefer `where T is Comparable` to `responds_to?`? | A named contract states intent and gives a stable diagnostic. A structural check can match an unrelated method with the same name. |
| Must a condition in `.adm` be a `Bool`? | An `Int32` condition is always true, including zero, as in Crystal. A forgotten comparison then goes unnoticed. |
| Which spelling calls a method only when the receiver is present? | The sketched `obj?.fly` would share `?.` with propagation. |

## Incremental compilation

Use clean compilation as the correctness reference. A per-file store can
hold immutable declaration and typed-specialization records, each with
its own dependency set. Key reuse by schema, compiler, language profile,
the owning module's source-semantics edition where applicable, options,
target, relevant source revisions, and resolved input identities. Encode
the edition in module semantic identity and cache keys independently of
the storage schema and compiler build before publishing disk records.
The two current source profiles select the admitted grammar. Edition
selection is a future boundary.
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

## Typed failure and propagation

### Concrete error sets and recovery

In an isolated experimental `.adm` root, a concrete function can declare
a simple enum or a union of distinct enums as its error set.

```adm
enum ReadError
  Short
end

enum ParseError
  Invalid
end

def read(x : Int32) -> Int32 fails ReadError
  if x == 0
    fail => ReadError::Short
  end
  x
end

def parse(x : Int32) : Int32 fails ReadError | ParseError
  value = try read(x)
  if value < 0
    fail => ParseError::Invalid
  end
  value
end

handle(parse(0), on(ReadError::Short, 41), on(ParseError::Invalid, 42))
```

The expression yields 41. Every declared variant needs one arm of the
success type. Only the matching arm runs on error. All arms are skipped
on success. A primitive error accepts one lazy fallback. User-defined
functions named `handle` or `export_result` retain their call syntax.

The compiler resolves each variant against its own captured root enum.
The admitted shape contains only unit members with distinct implicit or
literal Int32 values. Two types can share a member name and numeric value.
Private tags represent their distinct identities. A callee's error set
must be a subset of the caller's for propagation. Raw integers, aliases,
mixed primitive and enum unions, and repeated types are refused.

For a hosted product replace the final expression with a C export.

```adm
fun parse_value(x : Int32) : Int32
  export_result(parse(x), status(ReadError::Short, 7), status(ParseError::Invalid, 8))
end
```

The generated C function returns a status and accepts a final
`int32_t *` for the success value. A null output returns -1 before
evaluation. Only success writes the output and returns 0. Overflow
traps at C. The distinct positive Int32 codes are independent of
declaration order and private variant numbering.

### Syntax and scope

The fallible function has a success type and a distinct typed error
channel. Both outcomes remain distinguishable when the payload types
coincide. As a future generic example, `first` specialized with `T = NotFound` can return a
found element of that type or report an absent element. Keep the same
distinction between an item with value `nil`, exhaustion, and error in
the [pull protocol](#pull-iteration-and-resource-lifetime).

`.adm` declares the error type with `fails FrameError` and exits with an
error using `fail => error_value`. Success uses an ordinary result
expression. The following same-enum success example describes the design
for general enum values beyond the current scalar success types.

```adm
def first_or_missing(present : Bool) : NotFound fails NotFound
  if present
    NotFound::Item
  else
    fail => NotFound::Item
  end
end
```

The parser admits one `fails` clause after a `:` or `->` result
restriction on a concrete root `def`. The keyword follows the end of the
success restriction, and the error type starts on that same line. Both
restrictions use the ordinary type grammar. A statement separator can
introduce a call to a function named `fails` in the body. Generic headers,
nominal methods, and C exports cannot declare the clause in this parser slice.

The standalone `fail =>` statement belongs to that function's body.
Statement positions include branches of prefix conditionals, bodies of
prefix loops, and the `when` and `else` bodies of a statement-form `case`.
Value positions, `begin` and exception-handler bodies, and postfix
`if` and `unless` on the failure statement are outside this parser slice.
A nested callable body needs its own failure channel.

The failure operand starts on the same line as the arrow and uses ordinary
value syntax, with normal grouping available for line breaks. `fail(value)`,
`self.fail(value)`, named arguments and hash entries keep their existing
grammar. On pinned Crystal 1.21.1, `return error: value` discards the named
argument and returns `nil`. Crystal rejects the fat arrow in a
`fail => value` statement, so this spelling gives an explicit refusal on
transfer.

The syntax tree records the error type in `FailureRestriction` and the
failure statement in `FailureReturn`. The initial native path lowers
concrete root functions in a standalone single-file `.adm` project with
an unqualified `Int32` or `Bool` error type or a declared error set. Imports
do not yet carry a typed failure channel across files. The native API
for a bare source revision parses with the Crystal profile.
The standalone path checks every fallible body, including unused
definitions. It checks ordinary bodies when reached through calls.
On the concrete scalar path, private callables carry distinct tags for
success, typed failure and checked overflow.

An unrelated `fails` declaration preserves graph selection for a generic
or qualified entry, including an admitted static method. Before publishing
such a graph the compiler checks all fallible bodies and their transitive
concrete helpers against the same captured source. It independently checks
the resulting body set and call edges, then discards those bodies. Only
the selected graph is emitted. This mixed profile requires unique root
function names. A graph call into a fallible function has no error channel,
and a fallible body cannot demand a generic specialization. Both directions
are refused at the call. The [product matrix](../spec/native/product_compatibility_spec.cr)
checks both declaration orders, executable results and refusals without
publication.

The program root and ordinary functions can recover with `handle`.
They have no channel for `try`. A direct fallible call without propagation,
recovery or a checked export mapping is refused even in statement position.
The [product matrix](../spec/native/product_compatibility_spec.cr) runs
authored entry points and links C and C++ clients. A separate LLVM
driver tests private tags and primitive payloads directly.

Propagation evaluates its operand once,
yields the success payload or returns the compatible error from the
enclosing function. Require a fallible call to be handled explicitly,
including in statement position where its result would be discarded.
Require a typed error channel on the operand and a compatible enclosing
channel. The concrete scalar path checks the resolved operand's channel
first, regardless of unrelated `fails` declarations in the file. The
qualified scalar graph reports the missing enclosing channel before
resolving the operand. Report an unhandled failure or a missing or
incompatible channel at its source expression. Primitive types must match
exactly. Named error sets can widen. These
checks also apply in a short-circuited operand.

In `fail => try read(1)`, an error from `read` exits the enclosing
function with that same error. On success its value becomes the payload
of the explicit failure exit and must have the declared error type.
The same evaluation order applies inside a conditional failure operand.
A prefix `if` or `unless` whose only arm always exits with a failure
can guard the rest of the body without an `else`.

In the [scalar cleanup profile](ADAMAS_SCOPE_CLEANUP_SDD.md),
`defer(release(h))` captures the current value of `h`. Fallthrough,
early `return`, direct `fail =>` and propagated `try` each run the
registered call once. A failed acquisition before registration bypasses
it. A checked native trap does not unwind. On success, cleanup precedes
postconditions and result publication. Short-circuit evaluation still
checks the type of an untaken operand. At runtime that operand has no
evaluation, propagation, or cleanup effects.

For a fallible close, register an [owned cursor](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-cursor-and-fallible-close)
instead. Its typed result can carry the work failure and the close
failure together.

The opted-in `.adm` parser admits receiver-free `try` in ordinary value
expressions. It publishes one source-owned `TryPropagation` node with a
single operand. `try read_header(bytes)` and `try(read_header(bytes))`
select the same operand. The parenthesized spelling retains its grouping
node and span. An explicit receiver invokes an ordinary method, as in
`self.try(value)` or `value.try { ... }`. Crystal retains its existing
call syntax.

Calls, member access and indexing bind inside the prefix. Binary
operators bind outside it. For example,
`try read_u16_be(bytes, at: 2) + header_size` groups as
`(try read_u16_be(bytes, at: 2)) + header_size`. Each prefix acts on one
typed result. Adding two fallible reads requires a `try` at each
propagation site. Parentheses can group the operand or the unwrapped
result according to their position. A group immediately after `try` must
enclose the complete operand. The parser rejects `try(read()).value` and
`try(read())[0]` so the propagation site is visible in the source. Write
`try read().value` or `try(read().value)` to propagate after member access.
Write `(try read()).value` or `read()?.value` to access a member of the success value.
Use the same grouping for indexing. Whitespace before the group and a
line break before a selector follow the same rule. An unparenthesized
call still uses its ordinary argument grammar inside the operand.

In the short form the question mark directly follows the closing
parenthesis of a direct or receiver call. The dot follows immediately.
Each mark in `read()?.header()?.size` propagates once, using the same
error-set rules as the prefix. The parser preserves the predicate call
in `read?.value`, the nilable index in `items[i]?.value` and the ternary
in `ready() ? 1 : 0`. Grouped operands such as `(read())?.value` and
markers separated by whitespace are refused. Crystal keeps its grammar.
Native execution is limited to supported calls and members, including
`read_u16_be(bytes, at)?.to_u64` in a borrowed export. General nominal
member dispatch remains outside the concrete failure profile.

The operand's first token must be on the same line as `try`. An opening
parenthesis on that line permits normal multiline grouping. Apply
Crystal's ordinary call and block attachment rules to the calls around
and inside the prefix. In `try read_header(bytes) do ... end`,
`read_header` owns the block. In
`consume(try read_header(bytes)) do ... end`, `consume` owns it. A block
attached to the operand's call is part of the evaluation under `try`.
For an immediately grouped operand, put that block inside the group
as in `try(read() do ... end)` or `try(read() { ... })`. The parser
rejects the standalone forms `try(read()) do ... end` and
`try(read()) { ... }` because the propagation expression has no callee
to which the block can attach.
The standalone native slice supports propagation of one direct
parenthesized call, with optional grouping around that call. Blocks,
native `case` lowering and fallible generic signatures require separate
admission.

Exceptions from Crystal calls remain exception effects through the
propagation expression. The prefix handles the typed result only. A
C export returns expected typed failures through its declared status
contract. Adamas code uses a finite set of named variants, and the
export contract explicitly maps each variant to a stable numeric C
status. The same error type can serve contracts with different status
codes. Resolve mapping keys by their declared error type and variant.
Require exactly one mapping per variant and reject reserved boundary
statuses, including success. The generated header and wrapper consume
the same checked ABI facts. The wrapper dispatches on the outcome tag,
returns the declared status, and writes success outputs only on success.
Declaration order leaves status values intact. The mapped scalar export
requires `export_result` as its only executable statement after any
contract clauses.
The frame export maps each error explicitly to a distinct, non-reserved
`FrameStatus` using `handle`. Legacy throwing calls are outside this slice.
The future exception contract requires an abort before an exception
can unwind across the C export boundary. Admit
an export only when the target proves the required non-unwinding path.
Qualify this boundary with an authored `.adm` export and C and C++
clients linked against the unmodified compiler-published object and
generated header.
[Hosted failure tests](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#systems-witnesses).

## Additional design candidates

| Candidate | Evidence needed before adoption |
|---|---|
| Primary constructors, grouped field types, `Self` and expression-bodied definitions | Keep field and method roles visible. Check shadowing, initialization order, and the readable ordinary definition form. |
| UFCS and extension methods | Pin precedence and diagnostics when both a real member and an in-scope free function match. |
| Algebraic data types, destructuring and exhaustive `match` | The [native scalar slice](ADAMAS_MATCH_SDD.md) checks nested variant fields and excludes guarded arms from coverage. Extend this check to cross-file consumers while preserving ordinary inheritance and open hierarchy semantics. |
| Contextual construction, short lambdas and pipelines | Check for ambiguous conversions and capture behavior. A fused pipeline needs the same observation order, results and exceptions as the explicit pipeline. |
| Declared wire layout and nominal byte units | Start with byte reads and checked offsets in `frame.adm`. Qualify a layout declaration against those reads with explicit endianness, field widths, alignment and truncation. Qualify distinct offset and count types by rejecting their interchange. |
| Ownership across calls | Propose explicit borrow and transfer contracts at public and FFI boundaries after the shadow analysis. Track mutation and retention independently. Infer within a checked body where coverage suffices. See the [memory experiment](MEMORY_SDD.md#first-bounded-memory-slice). |
| Thread publication | Distinguish a transferable or immutable value from shared mutable state. Require a synchronization or exclusivity contract for shared mutation independently of reference counting. |
| Declarative generation | Exercise built-in declarations and bounded derives for getters, initialization and serialization before considering new `.adm` macros. Check generated signatures, source origins and dependencies when the input or generator changes. |
| Contracts and documentation examples | Compare a contract's success and failure in debug and release. Run executable examples through the same checked entry point as ordinary source. |
| Density and tooling | Compare matched `.cr` and `.adm` tasks for review time, verified changes, tokens, first-build success and corrected defects. Expose inferred types, ownership and allocation decisions through tooling when those facts exist. |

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

The [hosted decoder control](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#hosted-decoder-through-the-c-abi)
uses `frame.adm` to validate a frame header over caller-owned bytes. The wire
header contains two big-endian 16-bit fields, kind and payload length. The
C result has two 32-bit fields and is written only on success. The caller
keeps the input readable and the output writable for the duration of the
call. The control verifies the available payload length and leaves the
payload contents unread. Its status values are 0 for success, 1 for a
short header, 2 for a short payload, and 3 for a null pointer argument.

The control has a pinned Crystal object and an independent C caller.
The hosted ARM64 macOS export uses a root
`fun name(parameters) : Type ... end` in the opted-in `.adm` profile.
It admits one C export and can use local Adamas imports. Each explicitly typed
positional parameter and the result independently use `Int32` or
`UInt64`. Same-file scalar helpers use the ordinary `def` syntax.
Imported `export def` functions also keep internal object linkage.
A typed root `def` with no parameters can use either `def helper() : UInt64`
or `def helper : UInt64` in `.adm`. The bare header keeps the result colon
on the same line as the name and requires a statement separator before the
body. Horizontal whitespace on either side of the result colon is optional
in both `.adm` forms. They use the same typed function projection and check the
body when it is reached. Write `helper()` to call a scalar helper with no
parameters. The native scalar slice requires explicit call parentheses.
Root `fun` requires parentheses. The Crystal profile projects a bare `def`
through its `MethodDef` path.
A source export supplies the entry directly, so the file has no
top-level call or other executable statement. Multiple C entries,
unsupported ABI types, and a public name unusable in C or C++ are rejected
before publication. Exported names use ASCII C identifiers that start
with a letter. The name `main` is reserved for the C client.
Reject an export name that collides with a keyword, macro, or declaration
when the installed standard headers are included in C11, GNU C17, C23,
C++17, C++20, or C++23. Syntax-check the exact generated header in
each dialect before publication.
Reject names resolved by the manifested macOS SDK's `libSystem` stub,
including its POSIX exports. The system symbol stays reserved when an
export has a compatible signature. The refusal identifies the
authored name, the relevant language or system library, and the reason.
These checks are scoped to the manifested SDK and the standard headers
the pinned compiler can include. Clients own their other libraries'
namespaces. Future-library name patterns are outside this check.
[C11 draft §7.1.3](https://www.open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf#page=200).
[Clang language modes](https://clang.llvm.org/docs/UsersManual.html#differences-between-various-standard-modes).
The compiler publishes the object and header together. A successful
scalar C call returns the declared value. In a closed export graph whose
C parameter and result types are `Int32` or `UInt64`, each function
returns its value directly, including private helpers returning `Bool`.
Checked arithmetic in this graph traps at the overflowing operation
with `llvm.trap` followed by `unreachable`. The trap is silent.
Borrowed-byte and frame exports use status and result slots internally.
The executable test harness uses its overflow status to print `OVERFLOW`.
The scalar object exposes the authored export as its sole external
definition and has no unresolved references. Require independently
compiled C and C++ callers to resolve this symbol from the supplied object.
The C overflow caller observes `SIGTRAP` with empty standard error
before its continuation in both build modes.
[Scalar C overflow boundary](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#scalar-c-overflow-boundary).

[Native Boolean short-circuiting](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#native-boolean-short-circuiting)
covers the scalar C boundary. The native decoder composes bounded
byte access with explicit statuses and staged output. Its C cases
establish the reference for typed propagation and exactly-once cleanup.

In opted-in scalar code, `UInt64` accepts decimal literals with
`_u64` and the existing hexadecimal literals typed as `UInt64`.
Binary `+` and `-` on two `UInt64` operands produce a checked
`UInt64`. A sum above `UInt64::MAX` or subtraction below zero
traps at the overflowing operation within an integer-only C export graph.
LLVM uses `i64` with unsigned addition and subtraction overflow flags.
[LLVM addition](https://llvm.org/docs/LangRef.html#llvm-uadd-with-overflow-intrinsics)
and [LLVM subtraction](https://llvm.org/docs/LangRef.html#llvm-usub-with-overflow-intrinsics).

Arithmetic and comparison operands must have matching types.
`UInt64` comparisons use unsigned ordering.
Unsigned multiplication, wrapping and compound assignment operators,
and using `UInt64` itself as a condition require separate admission.
`UInt64` can flow through locals, helper calls and conditional value
arms. A top-level `UInt64` result requires the C export. The generated
prototype maps `UInt64` to `uint64_t` and `Int32` to `int32_t`.
[Checked UInt64 C boundary](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#checked-uint64-at-the-c-boundary).

### Borrowed byte input at the C boundary

In the experimental `.adm` native slice, the first parameter of a root
`fun` can be `BorrowedBytes`. Its C ABI expands that parameter to
`const uint8_t *` followed by `uint64_t`. The caller supplies a live
allocation readable for the declared extent for the entire call.
The view has one zero-based origin per C entry. It can flow through
locals and same-file scalar helper parameters. Source code cannot
construct, resize, rebase, return, or dereference a view as a raw pointer.
The first borrowed export has a `UInt32` result and any remaining
C parameters are `Int32` or `UInt64`.

Byte offsets and byte counts have distinct nominal types over `UInt64`.
Require checked arithmetic and the following operations for the decoder.

| Operation | Result |
| --- | --- |
| Offset + count | Offset relative to the same view origin |
| Offset − offset | Count, with a common view origin and ordered operands |
| Count − count | Count, with ordered operands |
| Offset + offset | Type error |

`bytes.start` supplies the origin as a `ByteOffset`. `bytes.size`
and `ByteCount.new(n)` supply a `ByteCount` from the C extent and
from a `UInt64` respectively. Comparisons use unsigned order and
require two values of the same unit. An unsigned underflow or overflow
in directly evaluated arithmetic traps at the scalar C boundary.
The target carrier for each unit is LLVM `i64`.

`bytes.null?` allows the caller to classify invalid input. The primitive
`try bytes.read_u16_be(at, ReadError::Short)` takes a `ByteOffset` and
a variant of the enclosing error set. It returns the two bytes in
big-endian order as `UInt32` on success. A null pointer, unrepresentable
offset or incomplete read propagates that variant. The earlier eager
fallback argument is refused. For this zero-based view the primitive
checks `at <= size` and `at <= Int64::MAX - 1` before computing
`remaining = size - at`. It requires at least two bytes before either
unaligned load.

`value, rest = try view.take_u16_be(ReadError::Short)` reads the first two
bytes and names the bytes after them. It needs no offset. A null pointer or
an extent below two propagates the variant. The frame reads both fields this
way. The [rules for a take](#a-prefix-and-its-remainder) end the use of
`view` and limit the use of `rest`.

The C byte-read fixture uses values above 65,535 for truncation and
invalid arguments to preserve its original scalar interface.
`UInt32.to_u64` zero-extends a value for count arithmetic. Two `UInt32`
values compare directly as unsigned numbers. `UInt32` has no arithmetic.

### Native frame C ABI

The fixed frame signature in an opted-in single-file project is
`fun name(bytes : BorrowedBytes, output : FrameOutput) : FrameStatus`.
It publishes a function returning `int32_t` and taking
`const uint8_t *`, `uint64_t`, and `struct decoded_frame *` in that order.
The result has two `uint32_t` fields, `kind` at offset 0 and
`payload_size` at offset 4. Its size is 8 bytes and its alignment is
4 bytes on the hosted target.

| Adamas status | C constant | Value |
| --- | --- | --- |
| `FrameStatus::Ok` | `FRAME_OK` | 0 |
| `FrameStatus::TruncatedHeader` | `FRAME_TRUNCATED_HEADER` | 1 |
| `FrameStatus::TruncatedPayload` | `FRAME_TRUNCATED_PAYLOAD` | 2 |
| `FrameStatus::InvalidArgument` | `FRAME_INVALID_ARGUMENT` | 3 |

Each non-null argument supplies an allocation with the readability or
writability required by its role for the whole call. The C entry returns
`InvalidArgument` if either pointer is null, before invoking Adamas code.
Only `Ok` publishes result fields to the caller.

`FrameOutput` is a call-scoped handle to private staging storage. It can
flow through local aliases and same-file helper parameters. The operation
`output.stage(kind, payload_size)` accepts two positional `UInt32`
values. It stages both fields, and a subsequent stage replaces both. The
C entry copies the staged fields to the caller only after the Adamas
function returns `Ok`. An `Ok` without a staged result traps. A failure
status or checked overflow leaves the C output unchanged, even if a helper
already staged a result.

Frame signatures use the exact two-parameter shape. The status is a
closed nominal value with the four authored constants above. Raw
integers cannot stand in for it, and the output handle cannot be
constructed, returned, or accessed as a pointer from Adamas. The decoder propagates typed errors through its helpers before mapping
them to the fixed statuses. General C aggregates and arbitrary output
layouts require separate admission.

Generate the C header from the checked export facts used by the wrapper.
Start with a scalar prototype under conditional C linkage for C++.
Use `(void)` for a zero-parameter prototype. Include the result struct
and stable status constants for the frame export.
Apply the dialect check to the complete header, including structure
tags, field names, and status constants. Check names in their C or C++
declaration scopes. Apply the system symbol check to externally linked
definitions. The C caller includes this header and keeps independent
assertions for the prescribed status values and layout.

Retire the compiler-owned `HostedFrameStatus`, `FrameOutput`, and
recognition of frame-specific names after the decoder can export a
source-declared success layout and finite error channel. The source
declarations must supply the existing C tag, fields, and stable status
mapping. The frame contract maps `FrameError::TruncatedHeader` to
`FRAME_TRUNCATED_HEADER` (1) and `FrameError::TruncatedPayload` to
`FRAME_TRUNCATED_PAYLOAD` (2). It reserves `FRAME_OK` (0) for success and
`FRAME_INVALID_ARGUMENT` (3) for invalid C pointers. The wrapper checks
the pointers before invoking Adamas.
The generated header and wrapper must preserve the four numeric statuses,
the existing field layout, and success-only output publication. The
independent C and C++ callers qualify the replacement before the fixed
ABI implementation is removed.

The ARM64 kernel experiment is parked at `776d21f9` on
`codex/freestanding-boot`. Its `docs/FREESTANDING_KERNEL_SDD.md` owns the boot
and serial monitor witnesses. Resume with a guest timer interrupt and wake
from `wfi`, followed by physical page allocation. Hosted language admission
and freestanding target admission use their own gates.
