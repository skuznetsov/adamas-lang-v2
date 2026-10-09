# Raw character literal SDD

Status: **VERIFIED within the bounded parser, current graph-v2 guard, and one selected full-Pin-AST fixture.** The receipts bind precommit worktree bytes based on HEAD `8d0712ba5dde02485bf9349f3eece5a82b6f2b28`; they are not postcommit executions. Root's adversary verdict is **ROBUST within the stated scope**.

## Admitted contract

The frontend scans and parses one raw, unescaped Unicode scalar between apostrophe delimiters in the existing admitted expression positions. The CharLiteral leaf stores the scalar's UTF-8 bytes as its value, has no children or unrelated metadata, and owns a source span including both delimiters. The parser admits raw LF and lone CR as one scalar. Empty, multi-scalar, missing-close, raw NUL, and malformed grammar cases are rejected with source-bounded diagnostics; CRLF is two scalars and is rejected. Escape spellings are valid Crystal syntax outside this raw-literal slice and remain tree-free Unsupported here. Invalid UTF-8 still fails at source revision validation.

The existing parser owners and validators remain responsible for where an expression can occur. The focused suite exercises the existing top-level/method, argument, receiver, initializer, control-flow, block-body, and typed-default corridors. A Char spelling in a method-name slot is Rejected by the method parser; this source change is included in the packet's production-source bindings. The typed-default witness checks syntax only: no initializer/type compatibility is inferred.

The leaf validator checks raw source bytes, scalar value, quote-inclusive span, no children, and absence of unrelated payload and declaration/call metadata. Owner validators continue to decide placement and reachability. The feature does not widen command-call grammar, receiver defaults, or arbitrary AST owners.

## Current candidate graph contract

The current candidate graph schema is adamas-v2-candidate-syntax-graph/v2. CharLiteral is appended to the kind domain, preserving prior numeric ordinals, and carries the raw scalar string. The current schema loader and graph checker reject stale v1 maps/views and mismatched or reordered duplicate kind domains; the bounded v2 guard passed.

This guard is not a fresh capture of the current compiler-source closure through the candidate graph producer. The selected CharacterProbe evidence below uses the separate source-span candidate wire and full-AST comparator. The historical 118-member source-only inventory for Adamas v2 (static local-require manifest schema `adamas-v2-static-literal-local-require-closure/v1`) is stale and does not qualify current graph-v2 production or prove parser acceptance. CharacterProbe is a direct fixture outside that inventory.

## Selected full-AST witness

The direct fixture is spec/frontend/fixtures/parser_source_span_full_file/character_probe.cr, with the complete root:

    class CharacterProbe
      def byte_code : UInt8
        '!'.ord.to_u8
      end
    end

Its source SHA-256 is 30e81d6b26a4c3ec28be459b50af3d9f40f97b9fa0ae18d43c169724c90ba7c5. Pinned Crystal 1.21.1, commit 73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef, emitted a complete Crystal::ClassDef AST of seven nodes. The selected source-span comparator matched that full AST against twelve candidate references, including source locations and guarded default metadata. The Char value maps to the structural tag {$char: 33} for the ASCII exclamation mark.

The exact selector tuple is profile source-span, call-block-full-ast-v1, generic-types-v2, and raw-char-literal-v1. The raw Char selector is explicit; the default selector refuses a Char node. The comparison used the captured full AST and source-span candidate wire, not a compact/name-only projection. The Pin parser anchor for the method-name boundary is source/src/compiler/crystal/syntax/parser.cr, DefOrMacroCheck1 and consume_def_or_macro_name around lines 6402–6420.

The projection helper's current scope excludes LF and CR even though the parser admits each as a raw scalar. It also does not decode escape spellings. No non-ASCII Pin parity is claimed.

## Verification and retained discriminator

The original parser RED was one example, one failure, zero errors or pending: baseline checks passed and the final Complete assertion failed because the apostrophe suffix was outside the parser slice. An early focused run then exposed that a Char after def was reported Unsupported instead of Rejected; method_parser.cr now rejects that malformed declaration-name slot. An early capture-contract control incorrectly rejected an existing ModuleDef root; its corrected guard preserves the actual allowlist. These failed attempts are retained as history, not green evidence.

The completed scoped verification is indexed in the [evidence packet](../.landmark/evidence/raw-character-literal-syntax.json): format27 checked 25 exact Crystal files with zero output; focus02 passed 409 examples; the v2 graph guard, capture-contract guard02, and raw-Char controls passed; the pinned capture recorded the full ClassDef AST; fullASTCompare01 matched seven Pin nodes to twelve candidate references; and full06 passed 95 specs and 1,384 examples. The individual records have separate input closures and snapshots. Full06's 2,431-row closure has snapshot SHA-256 51c065fd383fdc93b594b2c6e654ccd8a603cf585256084b03acfbac4bce05ac and is based on the stated precommit HEAD.

## Limits and decay

This slice does not add Char type semantics, .ord behavior, native Char lowering or execution, general source-closure graph production, whole compiler-source-corpus AST parity, full Crystal or standard-library compatibility, LSP performance, ABI guarantees, or S1/bootstrap capability. The full Crystal 1.21.1 S0 → S1 → S2 → S3 objective remains active.

Evidence decays if a bound parser/validator, schema/map, normalizer, comparator, capture or gate tool, fixture, Pin toolchain, selected roster, or input changes. Refresh the affected gate with a new source snapshot; do not relabel these precommit receipts as postcommit runs. The packet is an index to local records, not proof by itself.
