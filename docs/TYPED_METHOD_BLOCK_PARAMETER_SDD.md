# Typed method block parameter parser slice

**Status: VERIFIED within the parser and fail-closed guard boundary.** This slice preserves a typed named method block formal in the source-owned frontend tree. It does not add HIR, projection, typechecking, callable values, closure capture, native lowering, or runtime behavior.

## Scope

Crystal keeps a method block argument separate from ordinary positional arguments and describes its restriction with a proc notation. Before this slice, the Adamas method parser had no source-owned slot for that formal. The goal is to admit the measured declaration syntax, preserve its source facts, and bind its name in the method body while every downstream phase without callback semantics continues to refuse it.

The parser may admit receiver-free methods in the existing Module, Class, and Struct declaration routes. A receiver-qualified method route is outside this slice. This is specifically a nominal-method route: `parser.cr` dispatches a top-level `def` to `FunctionDefinitionParser`, so those top-level definitions remain outside the slice and must not be used to make the nominal-method RED pass. A method block formal is the final formal, after ordinary formals and before an optional method result restriction. It is not a `do |x|` attached-block header.

## Syntax tree shape

`MethodBlockParameter`, `ProcType`, and `ProcTypeInputs` are appended to `SyntaxNodeKind`; every existing enum ordinal is preserved. The nodes use only existing `SyntaxNode` payload fields:

- `MethodBlockParameter` has exactly one `ProcType` child. Its `name` is the binding, `name_span` covers the identifier, `header_span` covers the exact `&` byte, and `span` covers `&name : proc-type`.
- `ProcType` has a `ProcTypeInputs` child followed by an optional output type child. Its `header_span` covers the exact `->` bytes; its `span` covers the complete proc notation.
- `ProcTypeInputs` children are the ordered input types. The zero-input form has no children and a zero-width span exactly at the start byte of `->`. Initially, each present input and output must be a one-segment relative `Path`; no aliases or composed types are implied.

The method signature keeps ordinary parameter nodes in source order, then at most one `MethodBlockParameter`, then the existing optional method-result type. The block formal's name enters the same method-body lexical binding set as ordinary parameter names. Duplicate names across the two roles are rejected. The existing attached-block metadata path remains independent.

## Admission boundary

The pinned Crystal 1.21.1 syntax probe confirms the measured Proc spellings. Public Adamas parser tests establish the nominal owner routes, ordered tree shape, source binding, and rejection boundary. Admit only the following combined contract:

- zero proc inputs with an explicit relative Path output, written `-> NodeRef`;
- one or multiple ordered relative Path inputs, followed by `->` and an optional relative Path output;
- an omitted Proc output only with exactly one input, as in `StatementContext ->`;
- one named, typed, final `&name` formal, optionally preceded by already-admitted ordinary method parameters;
- receiver-free method declarations in the existing Module, Class, and Struct routes;
- a method body that can parse a reference to the bound block-formal name.

Within the new formal, `&` must be immediately adjacent to its name. The colon and proc notation use only horizontal spaces or tabs between the measured tokens; comments and line breaks within the proc notation are outside this slice. The method's already-supported outer header layout remains governed by its existing route.

Forms recognized by this parser but outside the measured subset return `Unsupported`, including anonymous block formals, untyped/defaulted formals, receiver-qualified methods, top-level function definitions, input/output types outside the one-segment relative Path route, zero-input Proc types without an output, and omitted outputs with zero or multiple inputs. Pinned Crystal source and syntax-only probes confirm that an anonymous `& : -> NodeRef` formal is accepted and that a bare `&callback : NodeRef` restriction parses as a type without entering Proc notation. Both remain outside this named Proc slice. A one-Path trailing-comma form is also refused as an unadmitted shape; its Crystal validity is not claimed. These observations do not imply alias resolution or broader type support. Other unmeasured forms remain outside the admission claim; do not characterize them as valid or malformed without direct source/probe evidence.

Malformed syntax and source-backed trees that violate the declared grammar must be `Rejected`: a non-final or duplicate block formal, a missing name before an arrow, adjacent Path names where a separator or arrow is required, empty/missing/reordered required children, forged marker spans, an arrow at the wrong byte, or moving the formal under an unrelated owner. The zero-input child span must be anchored exactly at the arrow start, so an empty span shifted into annotation whitespace is rejected even if the outer ProcType span is shifted with it. Existing method-result syntax remains separate. Parser source failures return `ParseStatus::Rejected`; valid but unmeasured forms return `ParseStatus::Unsupported`; forged public trees and the direct owner-guard probe raise `ArgumentError`. These API outcomes must not be conflated.

An omitted proc output is admitted only for the measured one-input spelling. Do not infer it from a missing child without preserving and validating the source form. The source-derived S0 AST anchor is that `Def` stores its block argument separately (`block_arg`) and `ProcNotation` stores `inputs` and `output`; a syntax-only probe confirms accepted source spellings but does not by itself establish AST field values or child order.

## Downstream boundary and schema impact

Current Project HIR accepts a single direct `self` method whose sole signature child is a result Path. Current native nominal static-method admission accepts only ordinary `MethodParameter` children and an explicit Int32 method result. Both remain fail-closed for the new kind, including a block formal with no explicit method result; it must not be mistaken for the method's result type. Add parser-admitted refusal controls to the existing HIR and native index specs, without changing those production consumers.

The source-span projection helper currently refuses unknown syntax kinds. This slice appends node kinds but does not change historical schema selectors, fixtures, or projection normalization. A parser `Complete` result therefore remains distinct from projection support and from semantic/native support.

## Verification and falsifiers

The pinned S0 syntax probe used the exact zero-, one-, multi-input, and omitted-output spellings below, with minimal `StatementContext` and `NodeRef` declarations. `crystal tool format --check` exited 0 with empty stdout/stderr, so the complete source file was accepted by the pinned parser. A separate syntax-only probe confirmed the anonymous spelling, and a plain-Path probe confirmed the bare restriction case; these probes establish syntax acceptance only. The initial `RLIMIT_DATA` setup failed before Crystal launched (`ValueError: current limit exceeds maximum limit`); the accepted syntax result came from the same source-only command under supervisor v3's 60-second deadline and stream caps, without that resource limit. `RLIMIT_DATA` would constrain only the data segment, not total RSS or virtual memory. The pinned source AST facts are `Def.block_arg` and `ProcNotation.inputs`/`.output`; the probes emit no AST dump, so the Adamas child order is established by its own public parser tests, not claimed as observed S0 AST order.

```crystal
struct StatementContext
end

struct NodeRef
end

class CallbackHost
  def parse(&parse_index : -> NodeRef) : Int32
    0
  end

  def lookup(&resolve : StatementContext -> NodeRef) : Int32
    0
  end

  def validate(&check : StatementContext, NodeRef -> NodeRef) : Int32
    0
  end

  def accept(&consume : StatementContext ->) : Int32
    0
  end
end
```

The public Parser RED is a focused spec under `class CallbackHost` that expects `Complete` for a zero-input formal such as `def parse(&parse_index : -> NodeRef) : Int32`; before implementation, the unchanged nominal parser failed at the `&` corridor. The expanded spec checks zero, one, and multiple ordered inputs, the measured omitted-output form, exact formal/proc/input/output spans, body `Var` binding, and the fact that a method without its own result still has only the block formal in its signature. An unwrapped top-level `def` is a separate `Unsupported` control because it takes the `FunctionDefinitionParser` route. Source-backed attacks cover a forged marker, a zero-input span shifted backward into whitespace while its ProcType span shifts with it, an arrow-only header span shifted away from the source arrow, a missing or reordered Proc child, and a foreign-arena Proc child. Malformed syntax (`Rejected`) is distinguished from forms outside this parser slice (`Unsupported`), including the observed anonymous and bare-Path forms, untyped/defaulted formals, empty-input/empty-output, and composed Proc restrictions. A separate direct ownership probe corrupts only the derived method-parent index and checks the nominal-owner diagnostic. HIR and native guard specs retain their existing receiver-free-owner refusals both with and without an explicit method result.

Verification used `/opt/mldata_ssd/adamas-v2/typed-method-block-parameter-20261017-01/run_typed_block_green_v5.py` with pinned Python `-I -B -S`, at HEAD `81c029f452d4dd9da044b4b3e043032314145307`. Format check passed with empty streams; the four focused specs passed 55 examples with 0 failures, 0 errors, and 0 pending; the full Crystal suite passed 1986 examples with 0 failures, 0 errors, and 0 pending. The two spec commands emitted only the known 199-byte linker search-path warning (SHA-256 `0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`). The runner verified unchanged source inputs across the run. Root's independent capture audit is `/opt/mldata_ssd/adamas-v2/typed-method-block-parameter-20261017-01/verification-green-v5/reports/root-audit-green-v5.json` (SHA-256 `2ea3f15fbce9d6e4f486854d4615dca8f9920a9efb912459bd15bb62d9c9172a`). The final runner summary is `.../reports/final-summary.json` (SHA-256 `d20afa5ed455fc60091a0b46bdde616ff6ab6e05c7a4609c9004c9cf0c7ae8da`).

The strongest failure is a forged tree whose nodes have locally valid spans but whose `&`, arrow, ordered inputs, output, and method signature do not reconstruct the same source-owned declaration. Another is a no-result method whose sole block node is accidentally interpreted as a result. Any projection output claiming support, HIR acceptance, or native execution is outside the verified boundary. The final SDD status edit followed the runner; the executable source/spec inputs and their run-time hashes were unchanged.

## Rollback and limits

Rollback is limited to this SDD, the newly added focused frontend spec, the named frontend parser/validator files, the `elsif_chain_ownership_spec.cr` header-diagnostic expectation, and the two directly relevant existing HIR/native guard specs. Do not touch native/HIR production, the candidate schema/normalizer, or unrelated work. No candidate build, schema history repair, or S1/S2/S3 claim is part of this slice.
