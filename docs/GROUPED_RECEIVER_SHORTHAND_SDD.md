# Grouped receiver-shorthand expression corridor

**Status: VERIFIED within the declared parser syntax, source ownership, selected
full-AST projection, and regression scope.** The focused 96-example and full
1,893-example gates passed, the 169-source inventory completed, and the final
explicit-opt-in replay matched all 61 selected full ASTs. Root's independent
audit was **ROBUST** within this bounded scope. This does not establish
whole-source compatibility.

## Current frontier

The isolated expression in `LexScanHistory#initialize` at
`src/adamas_v2/frontend/lex_scan_candidate.cr:334` is:

```crystal
@count = (@previous.try(&.count) || 0) + 1
```

The previous candidate stopped at the shorthand marker `[10574,10575)`.
Grouped parsing and selected projection now cover this expression, but the
whole file remains tree-free `UnsupportedSyntax` at receiver-method named key
`trivia_kind`, `[9630,9641)`: named arguments in receiver-qualified method
bodies remain outside this parser slice. The full-source inventory is
status-only; it does not claim AST parity for all sources.

## Admitted and guarded behavior

The established shorthand form remains a sole parenthesized receiver-call
argument in an authorized direct method-body expression or assignment slot.
The source-owned `ShorthandBlock` begins at `&`; its implicit receiver is the
zero-width point at the authored dot. That call/block relationship, body
source, marker bytes, receiver-spine proof, and source-order placeholder
allocation remain validated.

The extension propagates existing method-body authorization transparently
through source-validated grouping and both operand slots of these 14 measured
operators: `+`, `-`, `*`, `//`, `&`, `<<`, `<`, `<=`, `>`, `>=`, `==`, `!=`,
`&&`, and `||`. Group delimiters, legal source gaps, child slots/order/spans,
binary arity, and operator tokens must agree with source. Grouping proves
exact interior coverage: opener-to-child and child-to-closer gaps allow only
horizontal whitespace. Existing opening/closing layout restrictions remain;
newlines inside an admitted child, including an `&&` continuation, are not
blanket-rejected. A forged group for `(@values.map(&.positive?) + 0)` that
presents only the map-call child and hides `+ 0` is rejected. `||`/`&&` token
mismatch mutations are rejected.

The measured Pin envelope has one direct-body exception: when an admitted
binary, `And`, or `Or` is the sole `MethodBody` expression inside a group, the
projector treats that exact group as transparent and preserves its authored
span as the `MethodBody` span. Groups below an assignment or operator remain
ordinary `ExpressionsParen` nodes at their source spans; they are not promoted
to a `MethodBody` envelope.

Authorization cannot be reactivated in defaults/signatures, ordinary or named
call arguments, command arguments, nested shorthand bodies, or `do` bodies.
Unsupported postfix forms and signed-integer receiver postfix composition such
as `@seed+1.times(&.positive?)` remain suppressed. Unary numeric operators
remain guarded. `Not` is a parser-Complete regression control only; its
shorthand Pin projection remains guarded. The receiver-method named-key
refusal above is narrow; strict named-call ownership is preserved without a
broad exception catch.

The serializer's compatibility mapping is explicit opt-in only. It preserves
the historical `Block` fields `arg_count`, `call_is_parent`, `has_call`,
`has_unpacks`, `splat_index`, and `unpack_indices`, derived from the Pin Block
and its parent Call. The default surface (`argument_count`, `has_splat`, etc.)
remains unchanged. Opt-in `NilableCast` has empty fields and ordered `obj`,
`to` children; the default serializer still refuses it. Default bytes are
preserved, unknown selectors refused, and Generic locations retain their
existing mapping. No candidate schema or wire-shape change is included.

The original 0ad8 report records 11 historical Pin producer captures and its
own candidate result at that source. The current recheck of those 11 Pin
fixtures against the pre-change HEAD candidate matches eight ASTs and retains
three `NamedCallSourceIndexUnavailable` refusals unchanged from that baseline;
it does not reconfirm all 11 candidate pairs from the original report. The
final current replay separately reports 61 exact full-AST matches, 15 rejected
mutants, and two controls.

## Falsifier and verification

The forged-tree LF discriminator reproduced at `[74,75)`: the parser returned
`Unsupported` at the line feed, while the pre-repair owner validator accepted
a rebound baseline tree. The scoped owner-validator repair now rejects that
tree; the focused ownership spec locks this case. Root rechecked the actual
checker command and raw output, the current checker/projector hashes, a stable
930-input pre/post closure, EOF/reaping/group absence, and cleanup. Fifteen
executed mutants and the LF RED-to-green result support the bounded ROBUST
verdict. CRLF/comment gap correspondence outside executed cases remains
untested.

The admitted-operator roster was fixed by the authenticated fresh Pin matrix
at `/opt/mldata_ssd/adamas-v2/receiver-shorthand-prechange-20261016-01/reports/matrix-capture-summary.json`.
The uncoupled 31-case operator capture is
`/opt/mldata_ssd/adamas-v2/receiver-shorthand-prechange-20261016-01/reports/bare-operator-capture-summary.json`
(SHA-256 `8964a3838595135218ded863b5d8045f10fd6da35e9f70e3eeb7b8323dc2a52e`):
all 31 Pin cases were accepted; the old candidate had 14 left-slot guard
refusals, 16 right/other-slot refusals, and one existing parser-Complete `Not`
control. The 34-case capture's initial candidate REDs had a grouping confound;
the uncoupled capture established the baseline by operand slot.

Final gate evidence is bound to these external SUP03 runs and snapshots:

- Focused formatter/spec run: [summary](</Volumes/Nata's Data/MLData/adamas-v2/receiver-grouped-shorthand-focused-final-20261016-06/reports/summary.json>), SHA-256 `23d365c292130ffff4c713ab4c664c675114216ee602ece2687eecf073606024`; 16 formatter paths and nine specs / 96 examples passed. Post-format and post-test input snapshot: `7ee07e9a36738a81a9e9a18bf937138be707ed017876ddff5106b213fea3136a`.
- Full public suite: [result](</Volumes/Nata's Data/MLData/adamas-v2/receiver-grouped-shorthand-full-final-20261016-02/reports/result.json>), SHA-256 `a353497ee4d1ad693b6eee41914e1fc9dd063f74689f4aa86272090f6b96c66c`; 156 specs / 1,893 examples, zero failures/errors/pending. The supervised receipt is `steps/full-public-specs/step-result.json`, SHA-256 `3ec450737dc2dd543f6dc51bd8fbf185caae88943c735b54f310ed8d224f7a7b`. Its 1,242-input snapshot is `8ffc18ea56a63a3bfbe4e1f48ae373be81e1495e28a995b77757a035612526aa`.
- Parser inventory: [summary](</Volumes/Nata's Data/MLData/adamas-v2/receiver-grouped-shorthand-inventory-final-20261016-02/reports/parser-inventory-summary.json>), SHA-256 `38cf0fbfb5ea2877cfced5c23457591225d43503f903d84b9fbe7a351932e307`; 169 sources: 24 `Complete`, 144 `Unsupported`, one `Rejected`, zero driver errors. Raw JSONL `outputs/parser-inventory.jsonl`, SHA-256 `23e6384a9cd9d329d1d5a9a0ed6816115c8d533e27a1009e13f8ed23e43a73e7`; stable source snapshot `f518808414ec82825219839f70e02d155f0809938480bab7068e6a54fcf53223`. First `Unsupported`: `pinned_crystal_profile_paths.cr` `[507,508)`, union type syntax outside this type owner. Sole `Rejected`: `compile_command.cr` `[785,789)`, expected a constant path segment for generic type argument.
- Explicit-opt-in projection: [final report](</opt/mldata_ssd/adamas-v2/receiver-shorthand-binary-final-20261016-01/reports/projection-report-final.json>), SHA-256 `132f2a695ff659b9812adafa068d9cd70db1a85a9b733e48fccf06236accfbc8`; 61 exact full-AST matches, 15 rejected mutants, two controls. Candidate SHA-256 `ccb718b60164490f91b153a0176278e3c60f5d2aec9c636d91ea9f9d532e081a`, rebuilt from the current 169-source closure. Root audited 63 captures / 126 producer receipts and streams, binary and input hashes, and checker lifecycle.

The native guard confirms a complete parser tree is rejected by unsupported lowering without creating output or staging artifacts and preserves its existing destination sentinel. This is refusal evidence only: no native lowering/execution, block semantics, full Crystal/stdlib support, runtime, or `S0 → S1 → S2 → S3` claim is made.

Refresh the focused/full/inventory gates after any relevant source, spec, oracle, or runner change; refresh projection evidence after candidate, projector, serializer, or Pin-profile changes. Bind these reports to the committed source snapshot before carrying the claim forward.
