# Implemented features

## At a glance

This inventory separates syntax, source facts, and executable behavior. **Syntax is the default:** a frontend entry means the parser can publish a source-owned tree for the measured forms; it does not imply type checking, macro expansion, or execution. Semantic entries describe bounded facts, not a general resolver. Native entries describe only the tested source and target profile.

- The frontend shares scanner, expression, statement, assignment, call, and type productions across the owners named below. Source spans and child roles are validated before a tree is accepted.
- The semantic layer records immutable facts from a bounded local source closure. Unknown, absent-from-capture, rejected, and budget-exceeded outcomes remain distinct.
- The native backend executes selected scalar and project-call profiles on the manifested macOS/AArch64 toolchain. Its ABI is private to that target.
- Current parser-capture results and the full bootstrap boundary live in the [bootstrap SDD](docs/BOOTSTRAP_SDD.md). Detailed admission and rollback contracts live in the linked SDDs; this inventory avoids repeating run receipts and per-increment digests.

## Infrastructure

| Area | Capability | Boundary |
|---|---|---|
| Pinned regression runner | Runs the repository specs with pinned Crystal 1.21.1, verifies the executable version, and gives each run private temporary, home, and cache directories. | A green suite covers the checked repository state, not all Crystal behavior. |
| Crystal differential checks | Selected complete trees can be compared with the pinned parser through named normalization profiles. The whole-root comparator distinguishes matches, mutual refusals, incomparable inputs, unsupported gaps, and mismatches. | Selected parity is not global grammar or AST parity. See the [parser SDD](docs/PARSER_SDD.md). |
| Source capture | `CompileSession` captures an ordered, bounded local `require` closure and parses captured units without loading arbitrary packages or executing the program. Capture and parser outcomes are summarized in the [bootstrap SDD](docs/BOOTSTRAP_SDD.md). | This is not a general package manager or standard-library loader. |
| Scanner and parser | A lossless byte scanner feeds a demand-driven parser. Private cursor decisions do not become public tree IDs; invalid UTF-8 retains priority. | Only admitted lexical and grammar states are supported. Unknown or unfinished lexical state fails closed. |
| Source and tree ownership | Immutable source revisions own half-open spans, arena references, tokens, child roles, and statement boundaries. Validators reject stale revisions, foreign nodes, forged spans, and incomplete source coverage in the measured routes. | A hash or structurally valid tree is not proof of semantic correctness. |
| Versioned projections | Explicit legacy and V5 projections/codecs preserve only their declared node domains and reject unsupported nodes or versions. | No implicit schema upgrade or permissive fallback. See the [parser SDD](docs/PARSER_SDD.md). |

## Frontend syntax

All entries in this section are syntax and source-ownership capabilities unless a narrower consumer is linked. The parser does not infer types from their presence.

### Expressions, values, and operators

| Area | Supported forms | Boundary |
|---|---|---|
| Scalar literals | `nil`, booleans, source-owned decimal and base-aware integers, measured `_i32`, `_u32`, `_u8`, `_i64`, `_u64` suffixes, and bounded decimal floats. Spelling, payload, width, range, and span are validated together. | A literal accepted by the parser may remain unsupported by a semantic or native consumer. |
| Strings and characters | Quoted strings with measured escapes and interpolation expressions; Unicode and escaped character literals; ASCII symbol literals such as `:name`. | General regex, symbol, and contextual-colon classification remains open outside admitted positions. |
| Aggregate values | Tuples, arrays with ordered elements, nested arrays, typed empty arrays, nonempty hashes, and typed empty hashes in measured value contexts. | Container syntax does not establish element typing or native container execution. |
| Arithmetic and bitwise operators | Shared precedence for `+`, `-`, `*`, `//`, bitwise operators and shifts. Binary `&+` and `&-` use the additive tier; prefix `!`, `~`, and `pointerof` use measured unary productions. | Source-token authority excludes operator prefixes inside strings/comments and preserves compound/arrow token boundaries. Native support is narrower; see [scalar functions](docs/SCALAR_FUNCTIONS_SDD.md). |
| Comparisons and logical forms | Equality and relational folds, measured comparison chains, `&&`, `||`, and ranges (`..`, `...`) compose through shared expression positions. | This is grammar admission, not general operator overload resolution. |
| Groups, casts, and type applications | Parenthesized expressions, measured `.as(Type)` postfix casts, recursive generic applications in shared expression positions, and source-owned type operands. | Value-position generic syntax is not generic inference or specialization. |
| TypeOf syntax | Source-authenticated `typeof(expr, ...)` atoms in value and recursive type positions, with copied local bindings scoped to the operands. | Operands are parsed but not evaluated as runtime/native work; this adds no inference or specialization. See the [compositional grammar SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md). |
| Common expression composition | `if`/`unless`, `case`, `begin`, assignment RHS conditionals, range and call expressions compose in the explicitly admitted owners. | Statement/value placement is owner-specific and validated; unsupported placement remains a refusal. See the [compositional grammar SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md). |
| Macro syntax | Source-authenticated inline expressions and measured `MacroDef` declarations with parenthesized formals, template text/output/expressions, and `if`/`for`/`elsif`/`else` controls. | Parsing and source ownership only; declarations remain `UnexpandedMacro`. Expansion, evaluation, and native execution are not implemented. See [macro expression SDD](docs/COMMON_MACRO_EXPRESSION_SDD.md). |
| Annotation syntax | `@[Path]` expression atoms with measured positional/named arguments, plus empty `annotation Path ... end` declarations in admitted root, nominal, control, and value positions. | Syntax and source ownership only. Annotation effects are opaque to runtime inventories and refused by native consumers; formal annotations remain explicit `Unsupported`. See [compositional grammar SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md). |

### Calls, blocks, and control flow

| Area | Supported forms | Boundary |
|---|---|---|
| Calls and arguments | Parenthesized direct and receiver calls, measured command calls, ordered positional and named arguments, nested calls, receiver shorthand, selected top-level relative-path calls, and nominal-body command calls with positional local/instance-variable arguments, nested command calls, and the measured `local : typeof(local)` typed-local argument form. | Call shape and argument spans must match the source. Nominal argument expressions are replayed against local bindings; an argument-root typed local does not publish a binding into the surrounding scope. This syntax/source-ownership admission does not imply macro expansion or dispatch. |
| Blocks and Proc syntax | Measured brace and `do` blocks, block attachment in common postfix positions, postfix receiver-brace `if`/`unless` callbacks with one single-line ordinary-expression body and simple parameter, typed Proc literals in admitted owners, parenthesized and measured command-form positional `yield` expressions, and receiverless `super(...)`. Method signatures support named/typed block formals, typed anonymous `&`, optional Proc output types for named and anonymous method `&` formals, and final bare `&` without inventing a binding. Call-attached `do` and brace headers also accept six simple-local contextual formal names (`for`, `of`, `type`, `uninitialized`, `union`, and `verbatim`), with body references parsed as source-owned `Var`s. | Source/owner and lexical-binding checks remain; native lowering, general closure conversion, and Proc execution are not implied. |
| `if` and `unless` | Expression and statement forms, measured empty arms, `elsif`, postfix body modifiers, and assignment-RHS forms compose in their admitted contexts. | Conditional declaration scope remains guarded; only the explicitly supported ordinary runtime control profile is executable. |
| `case` | Subject-bearing `case`/`when`/`else`, selected empty-arm and `then` forms, leading-dot selectors, nested arms, and assignment-RHS `case` are admitted in measured body owners. | Pattern matching semantics and general branch type unification are not implemented. |
| Loops and transfers | Method-body `while`, measured `break`, `next`, and `return` ownership, including supported postfix `if`/`unless` forms. | Parser/source ownership does not imply runtime lowering except for the native subset below. |
| `begin` and rescue syntax | Common `begin` expression and bounded `rescue`/`ensure` body shapes retain source ownership. | Exception handling is syntax only; runtime unwinding and native exception support remain open. |
| Statement sequences | Shared expression/statement separators support measured newline, CRLF, semicolon, comment, and empty-body positions across methods, blocks, Proc bodies, and selected nominal/control bodies. | Only listed body forms are admitted; declaration-effect barriers are retained. |

### Assignments and definitions

| Area | Supported forms | Boundary |
|---|---|---|
| Assignment | Simple local, instance-variable, class-variable, constant-path, indexed, and receiver-property `=` assignment in measured positions; right-associative RHS composition; postfix `if`/`unless`; typed local declarations; measured local compound assignment; and shared 17-operator receiver-property compound-assignment syntax for bare getter calls in admitted expression owners. Outside `def`, ordinary IVar assignment RHS hides completed ambient locals but retains initialization barriers; typed IVar initializers use their separate ambient path. | Receiver-property `op=` targets exclude setter/write forms, getters written with parentheses or arguments, and grouping of the entire target. Ordinary direct nominal statements and `Proc` bodies remain outside this admission. Receiver-property `=` and `op=` are parser/source-ownership support only; setter/operator dispatch, runtime execution, and native lowering are not implied. Syntax is distinct from binding and lowering. Unsupported targets fail closed. See [common OpAssignment grammar](docs/COMMON_OP_ASSIGNMENT_GRAMMAR_SDD.md) and [compositional grammar](docs/COMPOSITIONAL_GRAMMAR_SDD.md). |
| Multi-assignment | Ordered flat local and instance-variable targets in file-root statements and represented receiver-free or `def self` method bodies, including visibility wrappers, admitted nested controls, shared `case`-arm statement positions (including a value-position `case`), and the protected body of an implicit method-tail `ExceptionHandler`; mixed measured targets, RHS calls/expressions, scalar and multi-target discard `_`, and postfix control in admitted bodies. | Parser/source-ownership support only. `case` subjects and `when` conditions remain expression slots; a value-position `case` wrapper gains no statement membership. Scalar assignment in a `when` header remains admitted. The protected-body case does not admit `rescue`/`else`/`ensure` arms, explicit `begin`, functions, callbacks, or `Proc` bodies. `_` is a target-only discard, never a readable variable or binding. Native multi-target execution is outside the current native subset. See [compositional grammar](docs/COMPOSITIONAL_GRAMMAR_SDD.md) and [scalar functions](docs/SCALAR_FUNCTIONS_SDD.md). |
| Nominal statements | Measured ordinary expression statements, assignments, calls, and control forms compose in module/class/struct bodies while declaration ordering and effect guards remain enforced. | This does not make arbitrary executable class-body code or declaration effects safe. |
| Definition headers | Root and nominal functions/methods, receiver-qualified and operator-named methods (including `===`), visibility wrappers, abstract declarations, and measured bodyless signatures. | Parsing a declaration does not resolve visibility, inheritance, or method dispatch. |
| Parameters | Typed and untyped parameters, defaults, mixed lists, measured multiline headers, keyword separators, optional final commas, supported instance-variable parameters, and typed external/internal parameter aliases. | Defaults are syntax facts; no general default evaluation or overload selection is implied. |
| Generic declarations | Ordered method-level `forall` syntax is preserved for root, nominal, and abstract declarations. | Syntax does not specialize a generic method. Native specialization is limited to the explicit profile below. |

### Types and nominal declarations

| Area | Supported forms | Boundary |
|---|---|---|
| Type grammar | Relative, qualified, and global paths; recursive positional or named generic arguments; nullable and grouped types; unions; and measured `self` result positions. | This is recursive syntax and source ownership, not a type resolver. |
| Aliases and stored declarations | Measured direct nominal `TypeAlias`, constant assignment, typed instance-variable declarations with optional direct `= expression` initializers, flat stored-field unions, properties, class variables, and include targets. | Typed IVar initializer support is verified only as direct-declaration parser/source syntax; no initializer ordering, type checking, field layout, runtime, or native claim. Alias expansion, property generation, and inherited lookup are not general frontend semantics. |
| Nominal declarations | Enumerated module, class, struct, and enum forms; structured paths; plain generic parameters; direct and visibility-wrapped methods; selected direct `self` methods. | Generic specialization, inheritance semantics, arbitrary metaprogramming, and complete declaration grammar remain open. |

## Bounded semantic facts

| Component | Current facts | What the facts do not establish |
|---|---|---|
| Nominal indexes | Ordered declarations from a complete parsed tree or bounded captured project; exact qualified-path queries; explicit `Found`, `AbsentWithinCapturedProjectInventory`, `Unknown`, and invalid-reference outcomes. | A miss is not global absence. No general name/type/inheritance/method resolution. See [semantic SDD](docs/SEMANTIC_SDD.md). |
| Project source snapshot | Immutable captured local units, ordered `require` edges, source revisions, nominal declarations, and source-owned body handles under explicit capture limits. | No arbitrary filesystem/package loading, execution, or incremental reuse. See [Project HIR closure SDD](docs/PROJECT_HIR_CLOSURE_SDD.md). |
| Declaration and call-site inventory | Source-ordered root and nominal declarations, exact calls/blocks, lexical owner, enclosing callable, spans, and coverage barriers. Unknown declaration effects remain visible. | This is not a complete call graph or macro expansion. |
| Native source bridge and callable index | Exact conversion between a sealed source snapshot and tree-owned HIR references; narrow signature queries and candidate-local formal matching for captured declarations. | No public overload-selection or `Ready` API, general actual-argument inference, or fallback based on body success. |
| Primitive authority and body checker | Snapshot-bound `::Int32`/`::Bool` annotation and supported literal facts; source-owned parameter/result checks under a supplied instantiation; linear body with final expression or return; nested direct calls remain pending. | These are internal conditional facts. They do not prove caller instantiation, select overloads, infer arbitrary types, or independently authorize native execution. See [cold typed-call SDD](docs/COLD_TYPED_CALL_DEMAND_SDD.md). |

## Executable native subset

Native claims apply only to the measured source forms and the manifested `aarch64-apple-darwin` toolchain. The function ABI is private to that target, not a stable public C ABI.

| Area | Executable behavior | Boundary |
|---|---|---|
| Target and instance facts | Manifest-bound target/layout queries use pinned Clang and LLVM target data for measured `Int32`/`Bool` carriers. BDWGC 8.2.12 allocation/root-policy facts are separately captured. | Layout and GC metadata do not prove emitted object layout, roots, allocation calls, object retention, deployment, or `S1`. See [target layout](docs/NATIVE_TARGET_LAYOUT_SDD.md) and [runtime facts](docs/NATIVE_INSTANCE_RUNTIME_SDD.md). |
| Scalar functions | Explicitly typed `Int32`/`Bool` functions, bounded signed and explicit-width integer literals, checked arithmetic, binary wrapping subtraction, selected arithmetic/bitwise/comparison operators, local mutation, measured control flow, and scalar discard assignments execute in debug/release profiles. `_ = rhs` evaluates the RHS once and returns its value without allocating a local slot. | General LLVM correctness, arbitrary type annotations, exceptions, and cross-target ABI are outside scope. See [scalar functions SDD](docs/SCALAR_FUNCTIONS_SDD.md). |
| Wrapping arithmetic | Binary `&+` has shared syntax and a bounded nominal-instance native lane. Binary `&-` has shared syntax plus scalar and nominal-instance native lanes. Prefix `&-` is admitted by syntax; pinned unsigned/custom overload behavior is verified, while signed `Int32` refuses it and no native prefix lane is claimed. | Do not infer native support from syntax alone. General operator overload resolution remains open. See [compositional grammar](docs/COMPOSITIONAL_GRAMMAR_SDD.md) and [native scalar contract](docs/SCALAR_FUNCTIONS_SDD.md). |
| Typed root/free calls | A single supported `forall` candidate can specialize when all method variables are bound by checked `Int32`/`Bool` actuals. Body results and inferred `Bool` predicates are checked; repeated-variable conflicts, result mismatches, competing candidates, primitive collisions, and applicable macros refuse before publication. | No general inference, overload resolution, generic nominal methods, or general bootstrap. See [cold typed-call SDD](docs/COLD_TYPED_CALL_DEMAND_SDD.md). |
| Project call graph | Bounded local-require graphs execute selected root/free functions and direct public static methods on fresh concrete owners, including measured helper-body calls and checked source results. | No arbitrary dispatch, inheritance, arbitrary cycles, broad CLI/package semantics, or full Crystal compatibility. See [common project call graph](docs/COMMON_PROJECT_CALL_GRAPH_SDD.md), [owner static methods](docs/OWNER_STATIC_METHOD_SDD.md), and [native instance product](docs/NATIVE_INSTANCE_PRODUCT_INTEGRATION_SDD.md). |
| Macro admission | Pinned default-prelude macro lookup and aggregate declaration effects guard each consumed call in both public compile routes. Applicable macros or unresolved effects refuse; source-owned Def stops and measured required/reopen cases are covered. | Macro expansion is not implemented. See [native macro admission SDD](docs/NATIVE_MACRO_ADMISSION_SDD.md). |

## Open boundaries

- General Crystal grammar, standard-library coverage, macro expansion, and S0-to-S1-to-S2-to-S3 bootstrap remain open.
- General name/type resolution, generic inference, overload selection, inheritance, closures, and whole-program semantic analysis remain open.
- Native array/hash execution, arbitrary multi-assignment, object allocation/GC roots, exception unwinding, stable/public ABI, and staged deployment remain open.
- Hybrid memory policies, general escape/taint analysis, LSP, incremental compilation, cross-target runtime support, and a production-grade package loader remain open; current source facts do not establish those behaviors.

Update this inventory when a capability changes at a committed implementation boundary. Use the linked SDD for the contract and evidence; keep per-run command details and historical snapshots at their existing evidence locations rather than duplicating them here.
