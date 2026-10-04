# Implemented features

This inventory summarizes bounded capabilities that have passed their scoped
completion gates in Adamas v2. Each evidence link establishes only its recorded
inputs and profile; it does not imply general Crystal compatibility. Work still
in progress does not replace a completed entry. “Syntax only” means the
frontend can represent the listed form, not resolve or execute it.

## Infrastructure

| Capability | Implemented level | Evidence |
| --- | --- | --- |
| Source ownership | Captures caller bytes in a source revision; UTF-8 `SourceSpan`s are half-open and revision-owned. `ArenaId`/`NodeRef` check reference ownership and bounds; they are not a custom region allocator or incremental-LSP facility. | [Source foundation](.landmark/evidence/source-foundation.json), [tree validator](.landmark/evidence/syntax-tree-validator.json) |
| Lexer and cursor | Lossless byte coverage for the admitted token/trivia subset. The eager `Lexer` facade and private cursor share one scanner; scoped private parser decisions can rescan uncommitted annotation colons as `TypeColon` and `?` only as `Question` under `TypeSyntax`. The public Legacy/eager token stream stays unchanged, and public IDs are assigned only on complete publication. | [Lexer slice](.landmark/evidence/lexer-slice.json), [cursor precursor](.landmark/evidence/contextual-cursor-precursor.json), [shared type parser status](.landmark/evidence/shared-type-parser.json) |
| Parser and tree ownership | Bounded `Parser` facade consumes private ID-free scanner events on demand for valid UTF-8; invalid UTF-8 keeps global priority. Events publish no public IDs or partial `LexedRevision`; complete parses demand EOF, and tree publication remains all-or-nothing. The standalone `Lexer.lex` facade stays eager. At the historical Gate A boundary this changed diagnostic selection without adding grammar; later syntax slices add grammar under their own evidence scopes. | [Parser slice](.landmark/evidence/parser-slice.json), [parser extraction](.landmark/evidence/parser-modularity.json), [tree validator](.landmark/evidence/syntax-tree-validator.json), [Gate A](.landmark/evidence/contextual-cursor-gate-a.json) |
| Differential infrastructure | Pinned Crystal 1.21.1 oracle and bounded native-toolchain manifests support scoped comparisons and native checks. These tools do not establish full-source AST parity or bootstrap. | [Oracle slice](.landmark/evidence/oracle-slice.json), [oracle manifest](tools/oracle/oracle-manifest.json), [native toolchain manifest](tools/native/toolchain-manifest.json) |

## Frontend syntax

| Capability | Implemented level and boundary | Evidence |
| --- | --- | --- |
| Expressions and statements | Selected integer/call/local-assignment forms, `+`/`*` precedence, parentheses, separators, and trivia are supported in the recorded scalar expression profile; additive and multiplicative expression grammar in nominal method bodies remains open. This is a bounded grammar, not a general Crystal parser. | [Parser slice](.landmark/evidence/parser-slice.json) |
| Source-unit forms | Plain one-line strings and source-ordered top-level `require` nodes. `require` is not resolved, loaded, or executed. | [Source-unit syntax](.landmark/evidence/source-unit.json) |
| Call-attached `do ... end` blocks | Syntax-only receiver-call blocks in ordinary method-body statements and local assignment RHS, with ordered `[Call, Block]` children, source-owned spans, nested body handling, and block-local syntax-binding restoration. Runtime capture/effects, block parameters, curly blocks, native execution, and general block compatibility remain open. | [Call-block SDD](docs/CALL_ATTACHED_BLOCK_SDD.md), [evidence](.landmark/evidence/call-attached-block-syntax.json) |
| Receiver-qualified instance-variable reads | Syntax-only postfix reads in admitted nominal method-body expression corridors, including repeated reads and existing method suffixes, with exact receiver and source-span projection. Field lookup/access, scalar lowering, and runtime behavior remain unsupported. | [Receiver-read SDD](docs/RECEIVER_IVAR_READ_SDD.md), [implementation plan](docs/RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/receiver-ivar-read-syntax.json) |
| Explicit-receiver nil predicate | **VERIFIED** syntax-only `receiver.nil?` postfix in admitted nominal method-expression paths, including measured horizontal, newline, and complete line-comment trivia around the dot and immediately adjacent empty parentheses. Twenty-four eligible full-AST fixtures (206 pin nodes) match; three pin-accepted out-of-slice contexts remain tree-free `Unsupported`. `nil??` and `nil?? true : false` remain tree-free `Unsupported`; native lowering remains fail-closed. This does not establish Nil semantics, execution, whole-closure parity, or general Crystal compatibility. | [Nil-predicate SDD](docs/NIL_PREDICATE_SDD.md), [implementation plan](docs/NIL_PREDICATE_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/nil-predicate-syntax.json) |
| Nilable cast | **VERIFIED** syntax-only `receiver.as?(Type)` in the measured nominal receiver-postfix corridor, with existing `Path` or `NilableType` targets. Nineteen cast cases and two controls match exact pin ASTs (182 pin nodes); valid unsupported forms remain tree-free `Unsupported`, and direct native lowering remains fail-closed. Ordinary cast semantics, runtime behavior, full-closure projection, and general Crystal compatibility are not established. | [Nilable-cast SDD](docs/NILABLE_CAST_SDD.md), [implementation plan](docs/NILABLE_CAST_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/nilable-cast-syntax.json) |
| Nominal declarations | Enumerated module/class/struct/enum forms, structured paths, plain generic-parameter syntax, and private/protected wrappers. Generic specialization, type resolution, and general declaration semantics are not implemented. | [Nominal syntax](.landmark/evidence/nominal-declarations.json) |
| Nominal methods | Bounded operator-named methods, receiver-qualified methods, receiver-free no-parentheses typed signatures, and selected parameter restrictions. These are syntax admissions, not method dispatch, overload resolution, or execution. | [Operator methods](.landmark/evidence/operator-method-syntax.json), [receiver methods](.landmark/evidence/receiver-method-syntax.json), [typed signature](.landmark/evidence/method-signature-no-parentheses.json) |
| Shared Path and nilable annotation syntax | **VERIFIED** syntax-only parsing of relative, qualified, and global Path type roots, caller-gated `self`, and repeated nullable wrappers in the existing typed annotation slots. The 32-case status matrix, two exact full-AST fixtures, preservation gates, and fail-closed consumers pass within the packet scope. This adds no type resolution, inference, or general runtime type support; qualified/global/nilable annotations remain outside the native scalar subset. | [Shared type SDD](docs/SHARED_TYPE_PARSER_SDD.md), [implementation plan](docs/SHARED_TYPE_PARSER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/shared-type-parser.json) |
| Same-line typed parameter defaults | **VERIFIED** syntax-only defaults in the existing parenthesized nominal typed method and instance-variable parameter slots, including `nil` as an expression and the recorded prior-parameter/special-call cases. Twenty-one captured full pin-AST fixtures, the 36-case status crosswalk, focused/full specs, preservation, and consumer guards pass at the evidence packet scope. That packet's scope does not evaluate defaults or type-check them; multiline compositions are documented separately, and the top-level scalar parameter corridor is unchanged. | [Typed-default SDD](docs/TYPED_PARAMETER_DEFAULTS_SDD.md), [implementation plan](docs/TYPED_PARAMETER_DEFAULTS_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/typed-parameter-defaults.json) |
| Same-line untyped method parameters | **VERIFIED** syntax-only required, defaulted, and mixed typed/untyped parameters in same-line, parenthesized, receiver-free nominal method signatures. Existing defaults remain syntax only; no inference, default evaluation, or runtime behavior is added. Top-level, receiver-qualified, `@ivar`, external/keyword/splat, no-parentheses, and multiline forms remain outside this slice. | [Untyped-parameter SDD](docs/UNTYPED_METHOD_PARAMETER_SDD.md), [implementation plan](docs/UNTYPED_METHOD_PARAMETER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/untyped-method-parameters.json) |
| Parenthesized nominal method-header line feeds | **VERIFIED** syntax-only typed ordinary-identifier headers in direct class/module bodies at the measured LF gaps after `(`, after a parameter colon, after a comma, and before `)`, including repeated LF before the close. Parenthesized `self.name(...)` headers require a result restriction; empty `()` is measured with `Int32` or `self`, and a `self` result is limited to zero parameters. Fifteen eligible full-AST fixtures (122 pin nodes) match; the receiver-generic control remains tree-free `Unsupported`. Defaults, untyped and `@ivar` parameters, comments, CRLF, newline-before-comma, and unmeasured forms remain outside. | [Method-header SDD](docs/METHOD_HEADER_SDD.md), [implementation plan](docs/METHOD_HEADER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/method-header-syntax.json) |
| Multiline typed nominal method parameters | VERIFIED measured structural LF positions for typed ordinary parameters composed with same-line defaults, typed @ivar parameters, and mixed lists under direct ClassDef/ModuleDef method ownership. The 33-row status matrix is 22 Complete / 7 Unsupported / 4 Rejected; 22 multiline full-AST fixtures (216 nodes) are part of 50 fresh exact comparisons (436 nodes). No default evaluation, type checking, arbitrary-wire authenticity, whole-source parity, or bootstrap is implied. | [SDD](docs/MULTILINE_TYPED_PARAMETER_SDD.md), [implementation plan](docs/MULTILINE_TYPED_PARAMETER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/multiline-typed-parameter-syntax.json) |
| Optional final comma in nominal method parameters | **VERIFIED** syntax-only one optional final comma after a nonempty parameter list in already admitted parenthesized nominal method headers. Eleven target compositions and two preservation controls were pin-measured; 28 candidate AST wires matched exactly, and the 22-row status route is 13 `Complete` / 6 `Unsupported` / 3 `Rejected`. Existing parameter-kind, receiver, owner, and trivia rules remain. Typed receiver plus post-comma LF is unmeasured; no type semantics, runtime behavior, whole-source parity, or bootstrap is implied. | [SDD](docs/TRAILING_PARAMETER_COMMA_SDD.md), [implementation plan](docs/TRAILING_PARAMETER_COMMA_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/trailing-parameter-comma-syntax.json) |
| Generic type application in nominal method signatures | **VERIFIED** syntax-only positional generic applications in direct receiver-free nominal method parameter restrictions and result types, with recursive ordered arguments, nilable wrappers, pinned AST projection, and owner/span guards. The earlier method-only packet's field/getter exclusion describes its historical scope; direct stored fields and typed getters are covered by the separate owner slice. `@ivar` parameters, receiver-qualified or visibility-wrapped methods, casts, superclass/declaration slots, generic resolution, specialization, and runtime support remain outside these syntax slices. | [Generic-type SDD](docs/GENERIC_TYPE_SYNTAX_SDD.md), [implementation plan](docs/GENERIC_TYPE_SYNTAX_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/generic-type-syntax.json) |
| Generic applications in direct nominal stored fields and typed getters | **VERIFIED** syntax-only recursive positional Generic/Nilable annotations in exact direct `TypeDeclaration([InstanceVariable, type])` fields and implicit `getter` calls with one typed `Var`, within final nominal bodies of ClassDef or ModuleDef (including struct/abstract flags and existing outer-owner visibility wrappers). The 39-row profile is 22 oracle, 12 Unsupported, 5 Rejected. Its 18 full-AST fixtures comprise eight owner forms (four ordinary owners plus four struct/abstract preservation cases) and ten preserved method controls, totaling 157 pin nodes. Owner/source guards and native lowering remain fail-closed. This adds no type resolution, specialization, field access, runtime, or whole-source AST parity. | [Owner SDD](docs/GENERIC_ANNOTATION_OWNERS_SDD.md), [implementation plan](docs/GENERIC_ANNOTATION_OWNERS_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/generic-annotation-owners.json) |
| Case/When statements | **VERIFIED** syntax-only ordinary subject-bearing `case` statements in direct method-body slots of a receiver-free `MethodDef` directly in the final `ClassDef`/`ModuleDef` `NominalBody`; receiver-qualified and private/protected-wrapped methods remain excluded. Ordered nonempty `when` arms, optional nonempty `else`, measured assignment subjects and comma/newline conditions, recursive arm bodies, and five exact pin AST projections (79 nodes) are covered. The 14-row matrix is 5 Complete / 8 Unsupported / 1 Rejected; owner guards and native fail-closed checks pass. This adds no Case semantics, pattern matching, exhaustiveness, lowering, runtime, or whole-source parity. | [Case/When SDD](docs/CASE_WHEN_SDD.md), [implementation plan](docs/CASE_WHEN_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/case-when-syntax.json) |
| Class variables | `@@name` expressions and direct nominal initializers are admitted. `+=`, `-=`, and `*=` are syntax-only in direct nominal members, bounded nominal-method statement/local-assignment-RHS slots, and the exact receiver-call `do ... end` block statement/local-assignment-RHS corridor. Scalar lowering remains fail-closed for class-variable `OpAssign`; no update or runtime semantics are added. | [Class-variable syntax](.landmark/evidence/class-variable-syntax.json), [compound assignments](.landmark/evidence/class-variable-op-assignment.json), [call-block SDD](docs/CLASS_VARIABLE_CALL_BLOCK_SDD.md), [call-block evidence](.landmark/evidence/class-variable-call-block-syntax.json) |
| Logical `&&` | Recognized in the recorded nominal/method syntax profile; consumers outside admitted slices remain fail-closed. | [Logical-And syntax](.landmark/evidence/logical-and-syntax.json) |
| Decimal `_u64` literal | Bounded decimal `UInt64` literal syntax with range and source spelling preserved. It is not part of the native scalar subset. | [Decimal `_u64` syntax](.landmark/evidence/decimal-uint64-syntax.json) |
| Whole-unit `SourceSpan` example | One bounded source unit parses and matches its 125-node normalized Crystal 1.21.1 projection. This is a syntax fixture, not full-source support. | [SourceSpan syntax](.landmark/evidence/source-span-syntax.json) |

## Narrow semantic capability

The nominal index builds an ordered declaration inventory from one complete,
in-process parse tree and answers exact direct-namespace queries. It publishes
an immutable snapshot and returns conservative `Unknown` when the required
closure is unresolved. It is not general name, type, inheritance, method, or
generic resolution, and it does not load required files.

[Nominal-index evidence](.landmark/evidence/nominal-index.json)

## Executable native subset

The native backend executes a bounded scalar program on the manifested
`aarch64-apple-darwin25.6.0` toolchain profile (macOS 26, SDK 26.5). Its
function ABI is private to that target; this is not a stable or public C ABI
and does not claim cross-platform support.

The admitted runtime slices include bounded signed `Int32` arithmetic and
checked overflow; `Bool` and `Int32` comparisons; selected `if`/`else` and
`while` behavior; mutation of prebound locals; and top-level explicitly typed
`Int32`/`Bool` functions with direct parenthesized calls. Comparison chains are
limited to the recorded primitive `Int32`/`Bool` profile. The shared-type
candidate preserves existing `Int32`/`Bool` scalar function behavior while
qualified, global, and nilable annotations remain outside the native slice.
This does not provide general type resolution or inference,
method dispatch, exception unwinding, or general LLVM correctness.

[Native slice](.landmark/evidence/native-slice.json), [scalar control](.landmark/evidence/scalar-control.json), [signed arithmetic](.landmark/evidence/signed-arithmetic.json), [comparison chains](.landmark/evidence/comparison-normalization.json), [typed functions](.landmark/evidence/scalar-functions.json), [toolchain manifest](tools/native/toolchain-manifest.json)

## Planned or open

- General contextual symbol-versus-colon classification remains open beyond the
  caller-scoped private `TypeColon` annotation sites; slash-versus-division/regex
  classification also remains open. Gate A keeps the existing `Legacy` scanner decision. See the
  [parser SDD](docs/PARSER_SDD.md) and [Gate A evidence](.landmark/evidence/contextual-cursor-gate-a.json).
- General semantic resolution, generic specialization, and method/overload
  resolution remain open; plain generic-parameter syntax does not imply them.
- HIR/MIR, hybrid memory and its general ABI, and taint/escape analysis are
  planned in the [frontier SDD](docs/FRONTIER_SDD.md), [memory SDD](docs/MEMORY_SDD.md),
  and [layout/ABI SDD](docs/LAYOUT_ABI_SDD.md).
- LSP, complete Crystal grammar and standard-library coverage, and the
  `S0 → S1 → S2 → S3` bootstrap remain open. The project goal and bootstrap
  boundary are recorded in the [frontier SDD](docs/FRONTIER_SDD.md) and
  [bootstrap SDD](docs/BOOTSTRAP_SDD.md).

Update this inventory when a capability is admitted by a later implementation
commit, keeping its level and evidence scope explicit.
