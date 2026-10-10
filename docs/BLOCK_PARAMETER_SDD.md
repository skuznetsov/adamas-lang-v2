# Call-attached block parameters

**Status: VERIFIED within the bounded syntax, source-ownership, candidate AST
projection, zero-parameter preservation, and current spec-gate scope.** This
does not close full Crystal compatibility or the S0 → S1 → S2 → S3 bootstrap;
no S1 stage is claimed.

## Admitted behavior

The existing receiver-call `do ... end` route accepts a nonempty ordered list
of distinct simple identifiers in `do |name[, name ...]|`. Each name is
syntax-bound before parsing the body. Reads become `Var` nodes; nested blocks
inherit the binding and may shadow it; the enclosing binding is restored after
`end`. Metadata is separate from authored body children. This records syntax
binding, not semantic identity or runtime capture.

Parameterized blocks are admitted in method statements, local-assignment RHS
values, the existing prefix-control body statements, and direct postfix
`if`/`unless` condition slots, including the postfix condition on `return`.
Condition-block bodies retain the existing expression-only rule. Prefix
conditions, operands, call arguments, arbitrary expression wrappers,
top-level blocks, general curly blocks, receiver shorthand, and disabled attachment
slots remain outside this `do ... end` slice. The separate postfix-condition brace form is specified in the [receiver-brace postfix-control SDD](RECEIVER_BRACE_POSTFIX_CONTROL_SDD.md) and indexed by its [evidence packet](../.landmark/evidence/receiver-brace-postfix-control.json); it is not general parameterized brace-block support. Specialized instance-variable and
class-variable assignments in expression-only condition bodies remain
tree-free `Unsupported`.

Malformed, duplicate, reserved, underscore, empty, multiline, and unsupported
header forms do not publish a tree. Parameterless blocks keep their historical
tree shape.

## Source and wire contract

Each block parameter carries its copied name and half-open source span;
`header_span` covers the opening and closing pipes, or is `null` for a
parameterless block. The tree validator checks revision ownership, identifier
bytes, delimiters, order, separators, uniqueness, and exact `do`/body/`end`
ownership. Block-only fields are rejected on every non-`Block` node, including
empty or forged values. Body children contain only authored statements.
Lowering remains fail-closed for these blocks and emits no executable artifact.

The external AST selector is `call-block-params-v1`, paired only with profile
`call-block-params-full-ast-v1`; definition schema remains
`call-block-full-ast-v1`. The external selector is a strict field superset of
`generic-types-v2`, which remains the internal field vocabulary. Only `Block`
wires add ordered `block_parameters: [{name, name_span: [start, end]}]` and
`header_span: [open_pipe, close_pipe_exclusive] | null`. A parameterless block
uses `[]` and `null`. Legacy projection preserves parameterless bytes and
refuses nonempty parameter metadata rather than dropping it.

## Verification and evidence

The immutable Pin fixture
`spec/frontend/fixtures/parser_block_parameter/call_block_params_pin_ast_v1.json`
(SHA-256 `44d6e42a8bb63d5a66212c1a85816aaf986d1661dd708a7b2a477e89a2f705a5`)
binds seven rows, 771 source bytes, and 80 Pin AST nodes. Candidate capture02
has seven complete rows and stable 2,252-input capture; the persisted checker
result matched all seven trees/80 nodes. It rejected 27 integrated wire
mutations, 54 disabled contexts, 15 wrapper-context laundering attempts, and
12 forbidden headers; direct-condition, wrapper-statement, and header
positive controls passed. The result is
`.cache/oracle/verification/call-attached-block/block-parameter-checker/runs/call-block-params-candidate-20261006-02/result.json`
(SHA-256 `a9f37a0f6c7a79b2473921e12b48144aabb17e32fe9b532635f5741c14567ebe`);
its bounded-run receipt is adjacent (SHA-256
`f53090f0be6c4429d3e28c82933e2930a6852dd25b1f721261ab025fb1b5c62a`). The
capture record is
`.cache/oracle/verification/call-attached-block/block-parameter-candidate/runs/call-block-params-candidate-20261006-02/record.json`
(SHA-256 `f827d0a5462e43baaf7d4c8ce8beb2d706b931b9a1f4e0b43ef449d5f9e47e38`);
its index SHA-256 is
`fb4435dda1b5ac855c81127156d34fdba0c252e98205693c102dd028e7440080`.

Compatibility04 passed on 2,255 stable inputs. The old and current
parameterless generic-schema wires are byte-identical at 1,926 bytes (SHA-256
`a18759e813fbef4c6d3321670d15cd75e8c5c7fbe1b88b25fbcda0d35a4f581b`); the
parameterized legacy-schema export exited 1 without writing output. Its record
is `.cache/oracle/verification/call-attached-block/block-parameter-candidate/legacy-exporter-compatibility/runs/legacy-exporter-compat-20261006-04/record.json`
(SHA-256 `6e17ac7ce14c88704ddedf3fac08be155925df97c73004ff4880dbde73fe829f`).

The fresh final gate used preflight03 (SHA-256
`aff4ff225367735c9b0419ad572bd0e9acdb68c64732a3d86f12b4a483f23b13`) and
completed at HEAD `c4d5928a9e442c721208e185ba9afdf7d75d4344`. Its record is
`.cache/oracle/verification/call-attached-block/block-parameter-final-gates/runs/block-parameter-final-20261006-03/record.json`
(SHA-256 `643011010869aa1eb696b0b8e0c954828b8a599ee531d8ca93cf5242a6733a0c`).
All 2,251 bound inputs remained stable; focused specs passed 119 examples,
the exact 15-path format check passed without changes, and the dynamically
enumerated 56-spec public roster passed 991 examples. Every phase exited 0
without timeout or output cap. The run used the pinned Crystal 1.21.1 binary
(SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`).

The focused command is `crystal spec
spec/frontend/block_parameter_spec.cr spec/frontend/parser_slice_spec.cr
spec/native/owner_static_method_spec.cr` using that pinned binary. The saved
preflight binds the exact 15-file `crystal tool format --check` command and
the exact dynamic public roster; reproduce a fresh run only from a fresh
preflight, since its input snapshot is the authority for the roster and
current bytes.

The whole-source03 observation remains status-only and historical
(`.cache/oracle/verification/call-attached-block/block-parameter-whole-source/runs/block-parameter-whole-source-20261006-03/record.json`,
SHA-256 `07bb0dfefbe5fc513860b632638d7b8c67ff806e2c044fa1e64c52711cf5bd19`).
It saw tree-free `Unsupported` at `next` `[1613,1617)` in the 2,746-byte
decimal decoder and at `=` `[986,987)` in the 1,368-byte raw-byte-range
source. Its 84 inputs matched during capture; a later rehash found only the
block-parameter spec changed after formatter correction, while the other 83,
including parser/driver and both witnesses, remained identical. This does not
establish prefix admission, whole-source AST parity, execution, or bootstrap.

Evidence history is compact: final-gate run02 stopped after its focused phase
because the formatter check found the spec needed formatting; its record is
`.cache/oracle/verification/call-attached-block/block-parameter-final-gates/runs/block-parameter-final-20261006-02/record.json`.
Compatibility run01 was a copied-harness require-path setup failure before a
pre-feature wire was measured, not an exporter regression; run04 is the
successful measurement.

## Strongest falsifier and remaining boundary

The strongest tested falsifier is context laundering: a valid postfix
`If`/`Unless` wrapper around a parameterized block call must still be rejected
under argument, operand, generic-expression, and return-value contexts. The
15 wrapper rejections and 54 disabled-context probes passed alongside positive
statement and direct-condition controls. Source-span forgery, block-only
metadata on non-Blocks, malformed headers, and legacy metadata loss were also
attacked. The bounded result is **ROBUST** for these exercised parser,
projection, preservation, and spec-gate boundaries.

Full-source AST parity, decoder and raw-byte-range completion, semantic
resolution, block capture/effects, native execution, full Crystal/stdlib
compatibility, and S0 → S1 → S2 → S3 remain open. Refresh the evidence after
any bound source, spec, fixture, projector, checker, runner, compiler, target,
or path-resolution change; the whole-source status capture additionally needs
a fresh run if its 84-file closure is used to support a current-state claim.
