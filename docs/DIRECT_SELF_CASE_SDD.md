# Direct-self Case/When syntax

**Status: VERIFIED only** within the bounded parser, owner validation, preservation, and selected full-AST projection recorded in the [evidence packet](../.landmark/evidence/direct-self-case-syntax.json). The receiver-free Case/When baseline remains documented in [CASE_WHEN_SDD](CASE_WHEN_SDD.md) and its control extension in [CASE_WHEN_CONTROL_SDD](CASE_WHEN_CONTROL_SDD.md).

## Admitted syntax

This extension admits a subject-bearing Case as a direct statement in an unwrapped `def self.name` method directly owned by a final `ClassDef` or `ModuleDef` nominal body. Case may nest in `WhenBody` and `ElseArm`. The Case-specific `valid_for_case?` signature policy is stricter than the preserved IsA signature policy: the measured corridor covers simple `Path` and `Nilable(Path)` annotations, including `Int32` and `Int32?`; Generic, Union, Grouped, and generic-Nilable parameter or result forms return `Unsupported` with no published tree. IsA admission remains unchanged.

The receiver-self grant does not change other receiver-method slots. Case at the root of receiver-method If/Unless, Case nested beneath If/Unless in a receiver Case arm, visibility-wrapped receiver methods, and Case inside a receiver call block remain Unsupported. The receiver-free Case-under-control permission remains separate and does not transfer to receiver-self Case arms.

## Tree and selected projection

The parser admits nonempty, source-ordered `When` arms and an optional final nonempty `Else`. The validated Case tree retains its subject, ordered arm/body edges, exact keyword and end spans, and source ownership. The existing `case-when-full-ast-v1` projection is unchanged. It matched one selected Crystal 1.21.1 ClassDef fixture containing direct and nested Case nodes: 23 Pin nodes and 38 candidate references. This is one selected AST pair, not corpus-wide AST parity.

## Verification and adversary result

Focus09 passed 105 examples; the dynamically selected Adamas v2 public suite passed 1,417 examples across 100 specs; format39 checked 17 paths. These are separate precommit operations with separate input snapshots at receipt HEAD `d33d8f57153ca05169036d338d05feb5853a1da6`; the packet binds the measured source and fixture bytes.

The root adversary review was ROBUST only for this bounded syntax and selected projection. It rejected six mutations: dropping the explicit Case selector, changing a literal value, changing Case or When exhaustiveness, changing false to integer zero, and swapping ordered arm edges.

Focused06 retained a genuine generic-nilable false-Complete failure and an earlier-source frontier assertion. Focused07 then isolated the remaining frontier failure at an earlier keyword; the strict nilable controls passed. Focused08 was a stale source-binding failure after a source rewrite, not behavioral evidence. Focus09 passed with refreshed bindings. These failures remain historical records in the packet.

## Limits and refresh

There is no Case type checking, pattern matching, equality or exhaustiveness semantics, lowering, execution, or native Case support in this change. Full-source AST parity, general Crystal/stdlib compatibility, LSP/performance, and S0 → S1 → S2 → S3 bootstrap remain open.

The post-marker all-member source capture stopped at order 20 after the prefix Not index stopped at a raw character literal. `method_keyword_separator_shape_validator.cr` was the throwing source, but its keyword-separator shape check was not the cause. No index was published; this attempt supplies no current source census or Case status counts. Refresh the selected evidence if a bound Case source, spec, fixture, projector, pinned compiler, runner, or gate input changes.
