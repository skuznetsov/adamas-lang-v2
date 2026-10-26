# Common call-block grammar SDD

## Current status

The shared brace and `do`/`end` block grammar, measured ordinary-statement call-block entry, postfix continuation after completed `do` blocks, and the simple local binding role of call-block formals are verified within their recorded parser, test, and capture scopes. Historical 122- and 225-fixture whole-AST runs recorded gaps and incomparable rows; those finite snapshots are not current whole-repository parity. Source capture remains `Stable/Rejected/NotReady` with no S1, and bootstrap verification remains `IN_PROGRESS`.

The formal-name slice admits `for`, `of`, `type`, `uninitialized`, `union`, and `verbatim` in both brace and `do`/`end` headers, with exact source-owned metadata and body `Var` binding. `out`, `class`, `end`, and duplicate names remain rejected. This does not borrow the broader method-definition parameter grammar or authorize new owners, statement forms, or native behavior.

## Measured formal-name boundary

Pin 1.21.1 parses each of `for`, `of`, `type`, `uninitialized`, `union`, and `verbatim` as a `Crystal::Var` block argument in both `do` and brace blocks, and parses a bare body read as `Crystal::Var` for each. Ordinary `item` is the donor in both delimiters. Pin rejects `out`, `class`, and `end` as block parameter names. The role-matrix run also found 16 contextual spellings accepted in literal-body headers; it measured ordinary bare-`Var` binding for only the six names above. The other ten spellings remain unpromoted gaps, not claims of invalid Crystal syntax.

The focused candidate RED at `cb0e66b` is `/opt/mldata_ssd/adamas-v2/common-call-block-formals-red-20261025-02`: 47 examples, 14 failures, 0 errors. Twelve failures are the six measured names in both delimiters; two more show duplicate `for` is refused at the generic keyword gate instead of reaching the duplicate-name guard. The ordinary donor and tree-free `out`/`class`/`end` refusals pass. At that baseline, `BlockParameterParser.valid_parameter_name?` rejected every lexer keyword, causing the positive RED.

Admitted surface: ordinary suffix-free simple identifiers and the six measured contextual names as simple local block formals. Keep uniqueness and exact source ownership. Keep `out`, `class`, and `end` refused. Do not generalize to the ten other Pin-valid header spellings, method-definition formals, typed/splat/destructured parameters, `_`, suffixed names, or empty/duplicate slots. The six-name regression checks `BlockParameterMetadata` order, exact name/header/body byte spans, and that each body read is a `Var`, not a `Call`.

Evidence: Pin AST rows are in `/opt/mldata_ssd/adamas-v2/case-block-formal-matrix-20261025-01/pin-run.stdout.raw`; the broader role matrix is `/opt/mldata_ssd/adamas-v2/case-block-formal-role-matrix-20261025-01/run.stdout.raw`. The RED argv, source identities, status, and raw output are retained beside the RED path.

## Preserved grammar and authority boundaries

- A block is an ordered sequence of zero or more statements. Empty candidate bodies have `Block.children = []`; do not invent a source span for Pin's location-free `Nop`. Each block owns its exact opening and closing delimiter (`{…}` or `do…end`), optional header, ordered parameter metadata, and body children.
- A present simple-name header contains one or more distinct names separated by commas. Keep measured layout positions: line breaks are admitted after the opening pipe, after a name before a comma, after commas, and after a trailing comma. Comment/newline continuation is admitted only after a comma. Keep the horizontal-only pre-header rule and the measured refusal of a newline between `do` and its header pipe; do not fixture-match indentation.
- Preserve call owners: receiver calls and childless implicit calls are admitted for their existing brace/do routes. `CallForm::ImplicitArguments` attaches only on the do/end path when ordinary command parsing hands that exact outer call to block attachment; brace blocks do not attach to that form. Do not infer a nearest call, fixed method name, or arbitrary call form.
- `ParenthesizedDirect` assignment remains a separate narrow lane: it admits one Call body. The shared block grammar does not widen it to empty or multi-statement bodies.
- Statement-entry call blocks carry the actual `TopLevel`, `ControlBody`, or `FunctionBody` context. Assignment-RHS routes remain bounded to the existing ordinary parser paths. Conditions, Case subjects, Proc expression entries, and other unrepresented slots gain no authority from this slice.
- Preserve parser and tree checks for exact owner/call/block spans, source-backed parameter names, separators, body order, delimiter family, lexical binding and scope restoration, and existing `allow_call_block`/transfer guards. Do not widen native semantics.
- Do-block `rescue`/`else`/`ensure` clause forms, block arguments, named-argument owner lanes, unsupported call metadata, arbitrary call forms, and unmeasured parameter roles are not widened by this slice. Revisit each only with a source-measured owner and a focused falsifier.

## Existing bounded evidence

- Grammar and ownership base: `/opt/mldata_ssd/adamas-v2/call-block-projection-gates-20261022-12/format/result.json`, `focused/result.json`, and `/opt/mldata_ssd/adamas-v2/call-block-projection-gates-20261022-05/full/result.json`; the historical bounded AST receipt is `/opt/mldata_ssd/adamas-v2/call-block-projection-gates-20261022-05/whole_ast/temp-root/whole-ast-diff-kog1uf_4/receipt.json` (107 matches, 1 gap, 4 incomparable, 10 both-refused across 122 fixtures; the added 30 call-block fixtures had 26 matches and 4 both-refused).
- Source no-loss gate: `/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-call-block-source-capture-20261022-04/capture-01`; it preserves 55 prior Complete rows but source closure remains NotReady.
- Ordinary statement entry and assignment RHS: `/opt/mldata_ssd/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T183748Z-f5992bf7/result.json` (3,196 examples passed; its historical 225-fixture whole-AST comparison recorded 2 parser gaps and 20 incomparable cases).
- Postfix continuation: `/opt/mldata_ssd/adamas-v2/common-block-postfix-cursor-progress-final-validation-20261024-02/runs/full-03/receipt.json` (3,788 examples passed).

## Verification for the formal-name slice

The pinned focused gate passed 191 examples; the full suite passed 4,331 examples, and the formatter gate passed. The canonical source capture contains 280 units (222 Complete, 58 Unsupported), preserves all 218 prior Complete rows, and remains `Stable/Rejected/NotReady`. The final suite and capture evidence are under `/opt/mldata_ssd/adamas-v2/operator-case-equality-final-run-20261025-02`; the measured Pin rows and candidate RED are linked above. These checks establish parser admission, source ownership, and the recorded no-loss capture only, not execution, native compilation, source closure, or bootstrap readiness. Refresh the evidence after changes to the parser, lexer categories, block metadata validator, owner routes, or pinned oracle.
