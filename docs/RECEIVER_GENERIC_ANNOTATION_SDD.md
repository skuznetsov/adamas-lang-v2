# Receiver-qualified generic annotation slice: SDD delta v2

Status: **VERIFIED within the bounded syntax, source-authentic owner/slot, composition, preservation, native-refusal, format, and public-suite gates recorded below.** The gates ran against the working-tree feature bytes over base HEAD `5f30e9e52c963c6c75a512feae608c662c33fa49`. The atomic commit containing this SDD records those tested implementation bytes; the original gate receipts retain their base HEAD. Checkpoint10 at `a9785fef8013a812cbd5f13c63b93e28d49601e5` is historical for this changed source state. This supersedes the broad details of the earlier scratch proposal. No Pin capture/parity is claimed.

## Decision and boundary

Admit applied Generic types only in these two slots on an authored direct `def self.name` that is a direct member of the final NominalBody of a ClassDef or ModuleDef:

1. The restriction child of an ordinary named, typed MethodParameter.
2. The final result child of that method's MethodSignature.

A receiver-qualified method still requires an explicit result. Its parameters remain ordinary typed identifiers, without defaults or instance-variable parameters. The direct method cannot be visibility-wrapped. The two new roots admit the existing nonempty positional generic-application grammar and its exact Path/GenericType/NilableType tree shape. At either root, permit the existing Nilable suffix around GenericType. Within positional arguments, permit recursively nested GenericType and the existing Nilable suffix on Path or GenericType. Preserve argument order and exact source spans.

These slots inherit the method-header layouts already admitted independently: the single-line parenthesized layout and one ordinary final parameter-list comma are both supported. This adds Generic annotations at those typed slots; it does not widen parameter-list layout grammar. A comma after the last method parameter (for example, `values : Array(Int32),`) is distinct from a comma inside the Generic application (`Array(Int32,)`); the latter remains governed by TypeParser's existing Generic-argument grammar and is not changed by this slice.

Keep `TypeCompositionPermission::None` at both new roots and for their nested generic arguments. The live `composition_permission(NominalMethodParameter)` root is already `None`; the distinct existing `generic_argument_permission(NominalMethodParameter, ...)` branch returns `Measured` for its generic children. Preserve that receiver-free behavior, but do not copy it into either new receiver position. Thus receiver Generic arguments cannot admit UnionType or GroupedType. SelfType, named/numeric/splat/empty arguments, defaults, and arbitrary nested owner nodes also remain outside this slice. `GenericArgument` remains a recursive child position, never an independently granted root.

Do not admit generic applications in value expressions such as `Set(Int64).new` or `Array(Int32).new(...)`; that is a separate ExpressionParser/owner-contract frontier. This slice proves syntax-tree admission only. It establishes no method type parameters, specialization, name resolution, type checking, lowering, ABI, native runtime, bootstrap, full Crystal compatibility, or LSP readiness.

## Live source facts

At the tested source state, `src/adamas_v2/frontend/type_parser.cr` defines the two receiver annotation positions, admits Generic applications there, and gives both roots and their nested Generic arguments `TypeCompositionPermission::None`. The existing `NominalMethodParameter` root remains `None`, while its existing Generic-child permission remains `Measured`; this slice does not change that receiver-free policy.

`MethodParser` has distinct receiver parameter/result position arguments defaulting to `Default`. `NominalMemberParser` supplies the receiver positions only on its direct nominal `def` path; visibility-wrapped paths do not supply them. Existing receiver constraints remain in force: an explicit result is required, Self results retain their no-parameter rule, and instance-variable, untyped, and defaulted receiver parameters remain denied.

`SyntaxTreeValidator` retains the receiver-free Generic owner path and checks receiver Generic roots through the separate direct-self owner route. Parameter Generic must occupy the ordinary MethodParameter restriction child; result Generic must be the final MethodSignature child. The existing signature shape is extended only at those positions. Nilable wrappers remain admitted under the existing shape, with their inner Generic roots checked by owner validation.

`DirectSelfNominalMethodOwnerValidator` retains its Path/NilableType/SelfType signature policy used by IsA ownership. The shared source-shell helper factors owner authentication only; it does not widen the typed-signature or IsA policy.

## Ownership design

The implementation factors a small source-authenticated `DirectSelfNominalMethodOwnerFact`, produced only after checking:
- exact MethodDef children [MethodSelfReceiver, MethodSignature, MethodBody];
- authored `def`, exact `self`, horizontal-only dot/name layout, source-owned name and closing `end`;
- MethodSignature and body source ordering;
- MethodDef is a direct NominalBody member and that body is the final child of a ClassDef/ModuleDef.

The fact contains only owner/slot identities (method, receiver, signature, body, nominal body, nominal owner), not type permissions. It is minted and consumed inside the current SyntaxTreeValidator pass, after that pass has checked the current arena/revision, child refs, unique-parent map, reachability, and source spans. Its index bounds are indexing guards; it does not authenticate arena or revision ownership by itself and is not a transferable/cached owner certificate. Both validators remint it from the current nodes and parent map. The DirectSelfNominalMethodOwnerValidator then applies its existing Path/Nilable/Self typed-signature policy unchanged. A new receiver-generic annotation owner validator proves only the parameter-restriction or final-result Generic slot and recursive ordered Path/GenericType/NilableType argument shape. This shares the source-authentic shell without cloning the existing validator or widening IsA.

The SyntaxTreeValidator keeps a pass-local `Set(Int32)` of successfully checked outer Generic roots. Each root is validated once even when the existing ancestor walk reaches it from nested Generic nodes. At the start of every validate! call, clear this set before any validation work; it is therefore scoped to one invocation even if the validator object is reused. It is never shared across trees or revisions, and failed checks are never memoized. Direct helper probes construct fresh validators and remain uncached. This only bounds repeated validation work; it is not a measured performance or LSP-speed claim.

The generic-owner walk must distinguish a root from a nested application: nested GenericType is admitted only as an ordered argument beneath a root already owned by one of the two slots. A root may be wrapped by the existing NilableType suffix chain. No union or grouped type may enter through a forged generic argument tree.

## Parser changes and guardrails

`TypeParser` adds only `ReceiverMethodParameter` and `ReceiverMethodResult` as annotation roots. Both are Generic-application roots with `None` composition, including recursive Generic arguments. These positions are not used by IsA, casts, or expressions.

`MethodParser` receives distinct receiver parameter/result positions, each defaulting to `Default`. The direct nominal `def` route supplies them; receiver-free methods keep the prior arguments and visibility-wrapped receiver methods remain ungranted. Instance-variable parameters continue through the default position and the existing receiver guard. Self parsing, required-result behavior, receiver defaults, and receiver-free Generic policy are unchanged.

`SyntaxTreeValidator` routes a receiver Generic root to the new owner validator only when it is an ordinary MethodParameter restriction or the final MethodSignature result. It preserves the exact restriction child and final signature index. Generic under an InstanceVariableParameter, a non-final signature child, a different receiver/owner, or a visibility wrapper remains rejected. The existing DirectSelfNominalMethodOwnerValidator signature checks are unchanged.

## Public RED drafts and controls

The executable scratch REDs are at `red/parameter/generic_receiver_parameter_red_spec.cr` and `red/result/generic_receiver_result_red_spec.cr`; each contains one public-parser example and resolves the live repository `spec_helper` through a dot-prefixed file-relative require. With pinned Crystal 1.21.1 and the fixed private runner (120-second whole bound, 115-second child bound, 5-second reserve, 1 MiB output cap), both independent baseline cases returned exactly one expected assertion failure, zero errors/pending, and `UnsupportedSyntax` at the Generic opening `(`. The sealed closure contained 2,404 logical rows and 2,398 unique physical paths because six aliases are retained from gate.snapshot; the exact gate snapshot remains authoritative. Parser run `owner-static-owner-20261008-20` is preserved as a superseded-control result: its 149 examples had two failures because old denial assertions covered a single-line typed header and an existing final parameter-list comma, both layouts already admitted independently of Generic type grammar. The corrected controls now assert Complete with exact receiver/signature/parameter/result spans; the fresh focused gate passed.

The integration guard spec covers:
- forged Generic result in a non-final MethodSignature child;
- wrong/malformed MethodSelfReceiver and a Generic-owning method that is not a direct member of a final ClassDef/ModuleDef NominalBody (including a visibility wrapper);
- a valid Generic subtree relocated to an unrelated same-spelled source occurrence or outside its owning signature/parameter source span;
- tree-free Unsupported controls for top-level receiver syntax, visibility-wrapped receiver Generic, receiver `@ivar`, defaults, untyped params, Self inside Generic arguments, type casts, and Generic value-position constructors;
- nested union and grouping inside a receiver Generic argument remain tree-free Unsupported, discriminating the new None composition policy from the existing receiver-free method parameter policy.
- native compiler fail-closed controls run only after parsing is independently Complete: Generic parameter remains `UnsupportedSyntax`; direct Generic and Nilable(Generic) zero-parameter results remain `InvalidType`; all assert no emitted/native program artifacts. No generic lowering is implemented.

Preservation controls run the existing receiver-free generic parser/guard specs and existing IsA parser/shape specs. The IsA target remains Path-only under its existing policy. A pass on the new positive cases is not a claim about the six inventory files becoming complete; only annotation barriers among those forms are in scope.

## Projection/parity audit

Keep Pin parity outside this syntax slice. The existing `generic-types-v1` selector does not authorize receiver-method Generic projection: `tools/candidate/source_span_pin_normalizer.py:3383-3394` forces the generic parameter/result flags false when MethodDef has a self receiver; `:3425-3432` allows only Path/NilableType receiver parameters and `:3434-3447` allows Path/NilableType/SelfType receiver results. The general selector grant at `:4569-4581` cannot override the receiver gate. The selector also requires the shared Def field schema at `:1986-1987`. The comparison harness fixes generic-types-v1 to an exact 27-row corpus at `tools/candidate/compare_parser_slice.py:1607-1610`, so adding receiver cases there would change a pinned contract.

If downstream Crystal parity is later required, make it a separately reviewed selector/corpus (for example, receiver-generic-method-types-v1), authenticate exact direct-self owner and result/parameter positions in the normalizer, add explicit receiver-only Generic projection branches at those method gates, and capture exact Pin 1.21.1 full-AST witnesses for parameter-only, result-only, nullable and nested-argument forms plus denial controls. No such normalizer, fixture, selector, or Pin changes belong to this slice. No Pin AST comparison was run for this feature.

## Integrated ownership and DoD

The integrated implementation and guard patch owns these 16 source/spec/schema paths:
- `src/adamas_v2.cr`: requires the two owner modules before their consumers.
- `src/adamas_v2/frontend/type_parser.cr`: two receiver positions; Generic-only admission; None composition through nested arguments.
- `src/adamas_v2/frontend/method_parser.cr`: explicit receiver-specific parser arguments; existing parameter/result paths unchanged.
- `src/adamas_v2/frontend/nominal_member_parser.cr`: receiver positions only on direct `def`; visibility route remains ungranted.
- new `src/adamas_v2/frontend/direct_self_nominal_method_owner_fact.cr`: shared source/owner proof; `src/adamas_v2/frontend/direct_self_nominal_method_owner_validator.cr` delegates shell authentication and retains its current signature policy.
- new `src/adamas_v2/frontend/receiver_method_generic_annotation_owner_validator.cr`, plus the narrow call/shape update in `syntax_tree_validator.cr`.
- `spec/frontend/generic_type_syntax_spec.cr`: the two public REDs.
- `spec/frontend/method_header_spec.cr`: receiver Generic Complete controls in the already admitted single-line and final-parameter-comma layouts; unrelated malformed-layout and receiver denials remain unchanged.
- `spec/native/native_slice_spec.cr`: independently syntax-Complete parameter/result refusals with exact existing native diagnostics and no emitted artifacts.
- `spec/frontend/generic_type_guard_spec.cr`: move the receiver-qualified `Array(Int32)?` result from denied owners into the admitted-owner controls.
- `spec/frontend/union_type_guard_spec.cr`: keep the forged receiver Generic-union tree rejected; update its assertion to the new receiver Generic-owner diagnostic.
- new `spec/frontend/generic_receiver_method_type_owner_guard_spec.cr`: forged owner/slot/span and parser grant-leakage guards. Do not add Pin fixtures or normalizer/comparator changes in this syntax slice.
- `tools/candidate/source_closure_candidate_schema.py` and `tools/candidate/source_closure_candidate_schema_v1.json`: refresh only the `syntax_tree_validator.cr` binding and relevant line citations. Keep schema ID, wire domains, field map, budgets, normalizer selectors, and corpus unchanged.

The 16-path source/spec/schema patch is accompanied by nine documentation/evidence paths (25 total): `docs/RECEIVER_GENERIC_ANNOTATION_SDD.md`, `docs/RECEIVER_GENERIC_ANNOTATION_IMPLEMENTATION_PLAN.md`, `docs/METHOD_HEADER_SDD.md`, `docs/TRAILING_PARAMETER_COMMA_SDD.md`, `docs/SOURCE_CLOSURE_ALL105_SDD.md`, `docs/SOURCE_CLOSURE_QUALIFICATION_PLAN.md`, `FEATURES.md`, `LANDMARKS.md`, and `.landmark/evidence/receiver-generic-annotation.json`. The two receiver SDD/plan paths are ignored by the current `/docs/*` rule and require scoped force-add at commit time. These notes preserve historical Pin/checkpoint evidence and state that no refreshed receiver-Generic parity or 107-member census was captured.

Run `spec/frontend/union_type_syntax_spec.cr` as an ordinary-union preservation input; it is not a modified path.

DoD sequence: (1) both independent public-parser REDs returned the expected tree-free baseline refusal; (2) the owner fact, receiver-only positions, parser wiring, source-binding refresh, and guard specs were integrated; (3) format20, focused parser/owner21, native fail-closed19, and full public14 gates passed on the tested working-tree bytes; (4) `git diff --check` and exact owned-diff review passed; (5) the atomic commit containing this SDD records the tested bytes, while the original gate receipts retain their base HEAD; (6) from that clean commit, prepare a fresh 107-member source-closure roster and measure the first-frontier census. The gates and diff hygiene are complete; only the fresh 107-member census remains outstanding. No S0-to-S1/bootstrap/compatibility/LSP completion claim follows.

Observed DoD signal: parameter-only and result-only public witnesses are Complete with exact Generic/Nilable structure and source spans. Wrong result slot, receiver, nominal owner, relocated source, excluded parser contexts, and receiver Generic union/group composition remain refused. Receiver-free Generic and IsA guards pass. Native sees independently syntax-Complete methods and still refuses the Generic parameter as `UnsupportedSyntax`, and direct/Nilable(Generic) zero-parameter results as `InvalidType`; no native program artifacts are emitted. Value constructors at inventory orders 22/36 remain outside this slice.


## Bounded verification status

The two independent baseline REDs passed their expected-failure contract at the Generic opening parenthesis; exact records and hashes are indexed in the evidence packet. Parser20 and earlier setup/format failures remain historical and are not current behavior evidence. Root reviewed parser20's two old method-header denials as superseded tests for an already-admitted single-line header and an already-admitted final parameter-list comma; parser21 replaces both with exact-span Complete controls.

The final gates ran in sequence through the reviewed input-closed adapter against the tested working-tree source/spec bytes over base HEAD `5f30e9e52c963c6c75a512feae608c662c33fa49`, pinned Crystal 1.21.1, and fixed 120/115/5-second plus 1 MiB bounds:

- Format20 checked the exact 14 `.cr` implementation/spec paths; exit 0, no output.
- Focused parser/owner21 covered nine selected specs: 149 examples, 0 failures, 0 errors, 0 pending.
- Native fail-closed19 independently covered `spec/native/native_slice_spec.cr`: 38 examples, 0 failures, 0 errors, 0 pending. Generic parameter and result methods were independently syntax-Complete before native refusal; no generic lowering is present.
- Full public14 covered the bounded 83-spec roster: 1,287 examples, 0 failures, 0 errors, 0 pending.

All four gate records report stable bound inputs and no timeout or output-cap event. The focused/native compiler emitted the known 184-byte nonfatal pinned-linker warning. The evidence packet binds exact records, streams, and implementation-file hashes. These gates establish this syntax and fail-closed scope only; they do not establish Pin parity, type/name resolution, specialization, Generic native execution, whole-source completion, LSP performance, full Crystal/stdlib compatibility, or bootstrap.

Checkpoint10 is historical at its `a9785fef8013a812cbd5f13c63b93e28d49601e5` source baseline. The two new reachable source modules make the next closure roster 107 members; no fresh 107-member census has yet been run. The atomic commit containing this packet records the tested implementation bytes; only the subsequent fresh census remains outstanding.
