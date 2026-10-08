# Ternary Expression Frontier SDD

**Status: VERIFIED within the bounded syntax, source/shape/owner guards, selected full-AST projection, preservation gates, and fail-closed native refusal scope.** Seven selected Pin trees match exactly (206 Pin nodes / 281 candidate references); the focused, full-suite, and format gates pass. This does not establish whole-production AST parity, runtime behavior, or general Crystal compatibility. See [.landmark/evidence/ternary-expression-syntax.json](../.landmark/evidence/ternary-expression-syntax.json).

**Current frontier:** the measured set includes scalar expressions at the `Crystal::Expressions` root and the exact production owner/body from `src/adamas_v2/semantic/nominal_inventory.cr`, in addition to bounded controls. The complete Crystal 1.21.1 and standard-library bootstrap objective, including S0–S3, remains active.

## Production trigger and evidence

`NominalCapturedUnitInventoryCollector.collect` is a receiver-qualified typed method at lines 131–133:

    def self.collect(result : ParseResult) : NominalCapturedInventory?
      outcome = collect_bounded(result, nil, nil, nil, nil)
      outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
    end

The unchanged production file is 11,450 bytes with SHA-256 `cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`. The current fixed-35 status-only run12 advances the first diagnostic to `begin` on line 151, span [4927, 4932). It remains status-only: none of the five production sources publishes a whole-production tree or establishes production AST parity. Run11 and its ternary-question-mark span [4154, 11450) are historical.

The preexisting IsA adjacent-ternary fixture is historical only: it did not exercise the production owner, typed `self` signature, or `outcome.inventory` arm. Row 44 now measures and matches the complete nullable-`Item?` IsA-plus-ternary tree; row 47 covers the exact production owner/body.

Crystal 1.21.1 parses this operator in `Parser#parse_question_colon`: it starts from `parse_range`, which delegates to `parse_or` and also handles range operators; for each question mark it recursively parses the true arm, requires a colon after permitted whitespace/newlines, then recursively parses the false arm. It constructs `Crystal::If` with `ternary: true`. The candidate composes a private `TernaryParser` around its existing ordinary expression tiers; that is not an upstream `parse_range` implementation, and range interaction remains open. This is source evidence for a compositional expression operator, not evidence that a handful of Bool examples define the language boundary. The pinned implementation is in `.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr` around lines 488–544; the pinned file SHA-256 is `547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8`.

## Admitted syntax contract

The parser recognizes `condition ? when_true : when_false` as a compositional expression at Crystal's measured precedence and association. One private callback-driven `TernaryParser` wraps existing ordinary expression callbacks across nominal and non-nominal entries, including top-level and typed-free-function expressions. Both arms use recursive full-expression callbacks; the helper receives no statement grants, parsers, or finishers. The candidate's existing expression tiers define this initial grammar; upstream `parse_range` interaction remains an open expansion, not a blocker or an admitted range tier.

Represent ternary syntax with the accepted payload-free `SyntaxNodeKind::Ternary`, with exactly three ordered child edges for condition, true arm, and false arm. Keep it distinct from block `If`; the Pin observer maps the node to `Crystal::If(ternary: true)`. Source validation must authenticate the question, matching colon, and child edges against the captured source revision, preserve the complete expression span, and reject punctuation borrowed from comments, strings, macro text, neighboring nodes, or clipped source spans. Final tree validation must reject missing, reordered, duplicated, foreign, or extra children and metadata.

The `?` after a type path is a different parse position from the ternary operator. In particular, the IsA target `Item?` must remain a `NilableType` before the later ternary question mark. A colon in a typed method header is not a ternary delimiter. A colon-prefixed Symbol arm is valid Crystal syntax according to the pinned parser, but the current Pin emitter has no `Crystal::SymbolLiteral` serializer case; that measurement is explicitly gated on a narrow observer adapter and must not be reported as a Pin syntax failure.

The expression operator is not an owner grant. The bounded IsA route is separately source-authenticated: an authored direct `def self.<method>` with a typed signature and final nominal-body placement can own an IsA predicate through a validated ternary edge. The measured row47 case includes a Private visibility wrapper around the enclosing ClassDef; that does not grant private/protected method-wrapper routes, typed receivers, block or Case/When corridors, shorthand, or unrelated self methods. Baseline02's typed-self header control passes, so `MethodParser` remains unchanged.

## Measured nominal scanner failure and cache invariant

The four nominal-entry refusals under focused gate label `owner-static-ternary-20261007-08` are historical RED evidence. Their UnsupportedSyntax spans began at `?` and ran through EOF: operator matrix [114, 726), nullable IsA [91, 116), receiver-free production arms [227, 271), and typed-self production [248, 292). The scalar top-level/typed-function entry passed, isolating that failure to nominal scanner context. Nested EmptyTypedHash and IndexRead scopes displaced the outer Ternary decision before `?` was demanded. The private scan-context overlay below fixes this measured composition failure; it was not a MethodParser barrier or evidence for a new expression tier.

The accepted scanner invariant is that a private scan context contains the existing base `LexScanDecision` and an orthogonal ternary-delimiter enablement bit. A cached scan step is valid only for the complete context and the exact current checkpoint. Changing either context coordinate discards any unconsumed buffered suffix and restores the committed checkpoint; already committed events are never reclassified. Base-decision scopes preserve the ternary bit, and the ternary scope restores the complete prior context through ensure-based cleanup, including exceptions. The overlay only enables ternary `?` and `:` recognition: `TypeSyntax` retains its existing punctuation rules, and eager/default `Legacy` scanning remains unchanged when the overlay is disabled.

## Measured, guarded, and deferred surface

The seven completed Pin captures each ended with PASS, stable before/after bindings, complete dense IDs, and EOF checks. Rows 43–47 contain 173 AST nodes and 13 ternaries: row43 has 83 nodes/10 ternaries, row44 has 14/1, row45 has 27/1, row46 has 21/0, and row47 has 28/1. Row49 adds 13 nodes and two ternaries at a Crystal::Expressions root, covering one top-level scalar expression and one typed free-function expression. Row50 adds 20 nodes and two ternaries for the adjacent/spaced nil-question boundary. Across rows 43–47, 49, and 50 there are 206 nodes and 17 ternaries. Row46 is a header control: its two Def nodes record has_receiver false and true. Row48 Symbol arms remain deferred because the observer lacks a Crystal::SymbolLiteral serializer; this is an adapter boundary, not a Pin parse failure. The rows distinguish:

- `||` and comparison precedence, right association in the false arm, nested true arms, and explicit grouping;
- newlines after `?`, before `:`, and after `:` as separate authored layouts;
- an IsA predicate whose type argument is nullable, followed by an independent ternary `?`;
- the production receiver-free expression with receiver calls and a nil arm, a typed receiver-free versus typed `self` header control, and the exact `NominalCapturedUnitInventoryCollector.collect` owner/body expression;
- scalar ternary syntax at the `Expressions` root, both outside a declaration and inside a typed free function.

Row50 measures a separate lexical boundary: adjacent `value.nil?? true : false` has an ordinary receiver Call named `nil?` as the condition plus ternary; spaced `value.nil? ? true : false` has a dedicated NilPredicate plus ternary. Bare `nil??` remains candidate-Unsupported. These are discriminating samples, not the language’s complete admitted surface.

## Measurement lineage and claim boundary

The seven selected capture rows and their exact source/fixture bindings are indexed in the implementation plan. The selected-comparison preparation is `.cache/oracle/verification/ternary-expression/preparation/ternary-full-ast-comparisons-20261007-08/preparation.json` (SHA-256 `1709cd70543ddcc8a5f26a0e017917f880bd5964c1b7d37a708a3072562a3bcd`). Root authenticated and replayed the seven immutable candidate wires against their Pin trees: rows 43–47, 49, and 50 match exactly, totaling 206 Pin nodes and 281 candidate references. This is selected whole-tree parity, not production-source parity. The evidence packet indexes each comparison record and wire hash; the preparation and run directories retain full inputs and raw receipts.

The focused, dynamic full-suite, and format records saw HEAD `e107b4f319c08174c46d9ea94f5303230502d2fd` and the same stable 2,367-input snapshot. A later separate project-native documentation/evidence commit moved HEAD to `8142a8cc7b339b7efdcaa5bd885aee7d9d5ffaf1`; do not recast the earlier runs as executed there. Any current-source claim depends on the root's final rehash of the declared input closure.

## Falsifiers and stop rules

The strongest remaining falsifier is a Pin-accepted ternary using an unmeasured operand/operator or owner corridor, especially the upstream range tier, that the candidate parses or projects differently. The source/shape/owner attacks and native fail-closed refusal are robust only within the exercised roster. Do not widen the grammar, owner permission, or semantic/native support without a discriminating Pin measurement and matching negative controls.

Stop and re-evaluate on source/input drift, a Pin/candidate mismatch, malformed input escaping as a publication exception, a newly admitted owner/composition without an explicit source and falsifier, or any change to the full-language/bootstrap objective. Drift in Pin producer bindings—the captured source, AST emitter/observer, capture runner or input closure, or pinned Crystal/toolchain manifests—requires fresh captures. Candidate parser, validator, or projector edits change consumer bindings and require a fresh sealed comparison against unchanged Pin source/tree captures; candidate-only edits do not by themselves require recapturing those trees.
