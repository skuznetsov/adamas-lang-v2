# Receiver-method Named-call Frontier SDD

Document status: `verified` for the declared legacy raw-schema-1 source-span slice. V5 source-closure coverage and downstream/native execution remain unverified.
Current frontier: source-owned parenthesized named calls directly inside nominal `def self.name` method bodies.
Bounded context: Crystal 1.21.1 parser, syntax-tree ownership validation, focused frontend/native checks, and the legacy raw-schema-1 source-span projection comparison described below.

## Admitted surface

- A parenthesized direct or receiver call with named arguments may be owned through the existing expression-only ancestry by a nominal `def self.name` body.
- The method retains the parser's current receiver-method signature grammar. In particular, a method with three typed parameters and a `: self` result is admissible here; this owner route does not inherit the unrelated Case signature policy.
- A source-authenticated `private` or `protected` wrapper may own the receiver method. Reuse `VisibilityReceiverMethodOwnershipValidator` for its exact wrapper, keyword, gaps, and nominal-parent proof.
- `ClassDef` covers the existing struct representation; a struct receiver-method positive must retain that owner route if its parser representation is `ClassDef`.
- Existing receiver-free named-call ownership and the existing attached-`do` callback route retain their current rules.

## Rejected surface

- A named key inside a call-block callback or Proc literal nested in `def self.name` remains tree-free `UnsupportedSyntax`, reported at the key span.
- Arbitrary non-`self` receiver methods, top-level receiver methods, detached call subtrees, and source/tree receiver mismatches do not gain membership.
- A candidate that omits the source-authored `self` receiver or private/protected wrapper cannot thereby pass as a different owner shape.
- This slice grants no typing, resolver, lowering, runtime, or bootstrap capability.

## Ownership laws

1. The parser may admit the key only in the bounded direct-self method corridor; call-block scope keeps the early refusal. Unsupported receiver forms remain tree-free parser results.
2. Named-call membership follows the actual parent map through expression-only wrappers to a `MethodBody`. The method must have its exact source-authenticated `MethodDef` shell, `self` receiver slot, signature/body/end slots, and final nominal `ClassDef`/`ModuleDef` owner.
3. A visibility-wrapped receiver method must pass the existing `VisibilityReceiverMethodOwnershipValidator`. A direct-member candidate must also be rejected when the source bytes show an authored visibility prefix whose wrapper edge was removed.
4. Reuse `DirectSelfNominalMethodOwnerFact.authenticate` only where its direct-member shape applies. Do not route through `DirectSelfNominalMethodSignaturePolicy`, broaden `ReceiverFreeNominalMethodOwnerValidator`, or widen Case-specific helpers.
5. Candidate-tree attacks start from a full parser-produced tree and are revalidated through `SyntaxTree`; no synthetic or altered parent map is evidence of acceptance.
6. If source ownership is not established before publication, return tree-free typed `UnsupportedSyntax`; a forged published tree must fail sealing with `ArgumentError`.

## Falsifier roster

- **Production-shaped positive:** parse `def self.trivia(kind : TriviaKind, start_byte : Int32, finish_byte : Int32) : self` containing `new(start_byte, finish_byte, trivia_kind: kind)`; require `Complete` and named-call membership.
- **Visibility positives:** admit both private and protected source-authored `def self.name` wrappers.
- **Struct positive:** retain direct-self named-call membership for a struct represented by `ClassDef`.
- **Callback boundary:** put `decode(key: value)` inside `callbacks.each do` within `def self.name`; require `UnsupportedSyntax`, nil tree/root, and a key-span diagnostic.
- **Proc-literal boundary:** put `decode(key: value)` inside a Proc literal nested in `def self.name`; require tree-free `UnsupportedSyntax` at the key span.
- **Forged receiver:** mutate a positive parser tree to omit or retag its source-authored `self` receiver and fully reseal it; require `ArgumentError`.
- **Forged visibility:** mutate a positive private/protected parser tree to replace the wrapper child with the method as a direct `NominalBody` child; require `ArgumentError` because source still contains the visibility prefix.
- **Regression controls:** receiver-free named calls and attached-block callback positives keep their current outcomes; arbitrary receiver-method named keys remain tree-free `UnsupportedSyntax`.

## Definition of Done

At this revision, the narrow gate is:

```sh
crystal spec spec/frontend/named_call_arguments_spec.cr spec/frontend/named_call_arguments_ownership_spec.cr spec/frontend/receiver_method_named_call_ownership_spec.cr spec/native/receiver_method_named_call_guard_spec.cr
crystal spec
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_receiver_method_named_call_projection.py --capture-root /opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01
```

The first command must pass the frontend positives, callback refusal, owner-forgery checks, existing receiver-free controls, and the native lowering refusal. The full Crystal suite must pass. The projection checker is limited to a legacy raw-schema-1 source-span carrier comparison: compare the selected fixture roots with Crystal 1.21.1 Pin's normal AST using the explicit `call-block-full-ast-v1` and `generic-types-v2` selector composition, and check deterministic repeated output plus selector refusals. It does not establish V5 `VerifiedView` publication, EnumDef parity, arbitrary full-file Pin parity, native execution, or bootstrap completion.

At the captured source freeze, the supervised projection checker passed with 10 full Pin AST projections, three `Unsupported` controls, and selector/owner falsifiers. Checker SHA-256: `cd58f55f09459adf4f446f5c6094ff3380ce4fe1b09ef16d34ac7e9330560d70`. Its report is `/opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01/reports/receiver-projection.json` (SHA-256 `28505bca0bf57446c73036a8aed92d4ce040eff1826550ec670ab475c3516506`), and its supervisor receipt is `/opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01/steps/receiver-projection/step-result.json` (SHA-256 `7d316e275780743970b1afdbc3ca4e867012ac3aa3d16efd0578e300d020a237`); observed exit code was 0, streams completed, child reaped, and process group absent. The fixture bundle manifest is `/opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01/reports/pin-fixture-bundle-manifest-v2.json` (SHA-256 `5001df90ab82608d6739579e7856420339876acb116c5220a60ef2a78573f2b3`). Root separately audited ten public `compare_files` comparisons (118 projected nodes), repeat equality, and six selector refusals. The frontend/native focused and full Crystal suite gates also passed; the full suite reported 1914 examples, 0 failures, 0 errors, and 0 pending.

An independent V5 source-closure projection check remains outside this slice's admitted publication boundary and stops with `CandidateSchemaV5Error: coverage source drift: src/adamas_v2/frontend/syntax_tree_validator.cr` when run as `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_source_closure_named_call_arguments_projection.py`. Root verified that this source is clean at HEAD (`4a2433ef6072b44852ce5f5d62accc4605e406f7d09232551a753f9bdee80dda`) while the V5 binding expects `a5fd66...`; this is a pre-existing stale V5 coverage binding. No schema binding was refreshed. This SDD makes no V5 coverage or publication claim, and the stale binding does not block the declared raw-schema-1 slice.

The gate-owned native refusal spec observes the public `NativeSliceCompiler` behavior: a newly `Complete` direct-self named-call tree is refused as `UnsupportedSyntax`, produces no new output or staging, and preserves pre-existing output with `OutputExists`. This does not establish lowering support or native execution. The command and capture manifest above bind this verification to the reviewed fixture set and checker source.

Boundary after these checks: direct named-call ownership only. Native lowering remains unchanged, and S1/S2/S3 completion remains open.
