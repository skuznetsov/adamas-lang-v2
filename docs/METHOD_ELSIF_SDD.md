# Method-statement If/elsif slice SDD

**Status: VERIFIED only within the bounded parser/ownership, selected projection, strict-v4 transport, and native-refusal scope recorded in the [evidence packet](../.landmark/evidence/method-elsif.json).** The result does not establish chain execution or whole-source compatibility.

## Admitted behavior

The parser admits statement-position If/elsif chains in existing method-statement body corridors: a direct `MethodBody` statement, nested admitted control or Case bodies, and the real child-1 `Block` of a `CallWithBlock` after the callback and nominal method owner validate. Top-level, expression, function-body, `ParserRun.parse_if`, arbitrary-Block, and `unless ... elsif` routes remain refused. An ordinary If after a final `else` has its own end and is not a chain member.

The topology is direct: each nonterminal If's child 2 is the next If. Each genuine member shares the final `end` independently matched from authored source. A one-statement arm stays direct; a multi-statement arm uses `Expressions`; an empty arm uses a zero-width `Nop` at the next marker. The condition-to-marker separator remains required, while the zero-width Nop touches the linked If without an extra separator. A terminal chain without final `else` anchors its Nop at the final end. The former If-to-Block-to-If model is refuted.

Every chain condition uses the existing method-If condition continuation, including its narrow simple local-assignment form. Assignment-in-elsif and Case-in-elsif are candidate-only controls with no retained Pin parity. Return, function, postfix, and `unless` condition forms remain refused. The ordinary explicit-else → nested-If → Case control is rejected by the public parser as Unsupported before tree publication.

## Source and ownership boundary

`IfChainSourceIndex` scans bytes without invoking the eager lexer or reading candidate kinds, names, spans, end spans, or edges. It skips comments, plain strings, and characters; distinguishes keyword tokens from member receivers, `::` members, symbols/labels, and identifiers ending in `?` or `!`; and derives matching `end` positions with a source-only control stack, including admitted same-line nested controls.

Metadata ranges and references are validated before source reads. Source-derived facts may support provisional layout and shape checks, but cannot grant shared-end authority. Existing owner validators run before the final chain seal. The seal reconciles source membership and marker positions, child-2 links, whole-tree ancestry, and independently derived final ends, then stores only validated member references on `SyntaxTree`. A detached authentic subtree rebased into a new arena fails with `if/elsif chain must be owned by an admitted method statement body`; a forged end span fails with `if/elsif chain end span must match the source-authenticated final end`.

The historical Case-under-block-If/Unless projector remains limited to its ten-fixture parity cohort and original 26-row 10/14/2 matrix. The current Case26 status matrix is separately 11 Complete / 13 Unsupported / 2 Rejected; it does not establish Case-under-elsif Pin parity.

## Consumer boundary

The native scalar lowerer refuses every sealed chain member before lowering conditions or arms, including an incoming-only terminal member selected alone. The exact issue is `if/elsif chains are outside the native scalar slice`. Ordinary scalar If remains in scope. No chain runtime or scalar execution is claimed.

## Verification and limits

Execution-05 passed all 10 integrated gates. The focused Crystal set passed 29 examples; the full suite passed 1,549 examples; the exact changed-Crystal formatter gate checked 23 paths. Five retained Crystal 1.21.1 Pin comparisons were Equal: four authentic chain comparisons (three direct Not chains and one HEX-U8 callback) plus an ordinary lexical-lookalike control with zero chain facts, selected through the existing `nominal-if-else-v1` projection. These trees total 98 Pin nodes / 126 candidate references. Eight candidate parses were Complete and their trees passed strict-v4 validation. Root's independent review rechecked all five comparisons, 20 retained text streams, and the stable 2,842-input snapshot and returned ROBUST for this bounded slice.

The source-authentic public-artifact controls comprise two accepted baselines and 30 rejected mutants; 32 is the combined total, not the rejection count. Source-family reorder, detached callback, terminal-Nop, profile/hash, and selector refusals are separately covered. Synthetic public envelopes establish caller-bound validation, not verifier-produced corpus provenance.

Execution-05 is tied to the dirty precommit worktree based on HEAD `84a9664c1b494ced4bf8ab9aff25478b758d8b95`, input snapshot SHA-256 `68087fb3010bb9d422afa79f2ecb71ce69719b87f334ba4b5e0189cf1f85f3e5`, and the receipts indexed in the evidence packet. H7ba's 128-source census is historical after this feature; a fresh all-source census, capture, and strict replay remain pending. No S1 stage or receipt exists. Full Crystal 1.21.1/stdlib semantics, type checking, chain runtime, whole-source AST parity, and bootstrap remain open.
