# Common String Interpolation and Command Literals

Status: **VERIFIED within the measured parser, source-ownership, and refusal scope.** The unfiltered Adamas suite passed 4,679 examples. The fresh parse-only capture was `Stable / Rejected / NotReady`, with 295 units (283 `Complete`, 12 `Unsupported`, none `Rejected`) and all 283 prior `Complete` units preserved. It does not establish command execution, macro expansion, source closure, or an Adamas compiler stage. See the [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

## Current contract

Ordinary double-quoted strings retain the existing `StringLiteral` path unless interpolation is present. Interpolated strings use ordered `StringInterpolationText` and `StringInterpolationExpression` pieces; each expression is parsed through the common expression grammar on the same source revision and arena.

Backtick command syntax is a distinct `CommandLiteral` atom. Its span includes both backticks and it carries no name, value, or terminator metadata. Its children are the ordered, nonempty text and interpolation-expression pieces inside the delimiters. An empty command has no children. An interpolation piece owns its ordinary expression as a child. Parser-demand scanning reuses the existing string and interpolation events; the active delimiter is checkpoint-owned, so replay preserves quote versus grave identity. The tests cover nested delimiter parsing and cursor replay. Source validation binds the pieces and closing backtick to the authored byte spans.

The measured command escape subset includes an escaped backtick and an escaped `\#{` marker. Pin-valid unknown, hexadecimal, and Unicode escapes remain unsupported here; `def backtick` name syntax is outside this candidate admission. Unterminated commands or interpolation do not publish a complete tree. This slice does not widen ordinary-string escape handling.

## Ownership and refusal boundaries

Backticks inside a parsed macro definition's raw template body are `MacroTemplateText`, not command literals. Command-atom facts are checked with the authenticated macro nodes from the complete parsed tree. A structurally valid standalone `SyntaxTree` establishes arena and span consistency; it does not by itself establish parser admission or discover a `MacroDef` omitted from the supplied tree.

The eager Legacy `Lexer` continues to return its existing unsupported result for command literals; it must not project one as `StringLiteral`. Native evaluation and frozen V4/V5 candidate projections remain refused. No command text is executed and no macro is expanded.

## Verification

The unfiltered suite and fresh capture satisfied the DoD: command spans and piece order, nested delimiter parsing and cursor replay, malformed boundaries, source-rebased delimiter and payload attacks, macro-template decoys, Legacy behavior, and native/projection refusal passed with the integrated frontend checks. The raw outputs are [suite](</opt/mldata_ssd/adamas-v2/command-literal-integrated-20261027-01/suite/logs/stdout.raw>) and [capture](</opt/mldata_ssd/adamas-v2/command-literal-integrated-20261027-01/capture/logs/stdout.raw>); the capture details and residual source boundary are recorded in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

Refresh this contract's evidence after changes to the parser-demand scanner, string frame/decoder, command source facts, tree validators, Pin source or executable, or capture inputs. A passing syntax suite does not establish runtime command semantics or source closure.
