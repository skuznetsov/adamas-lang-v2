# Common Call-With-Block Expression Syntax

**Status: VERIFIED within the bounded parser, source-integrity, regression,
format, diagnostic-capture, and selected normalized-AST scope below.** This
slice separates Pin grammar, Adamas public-parser support, immutable-tree source
validation, and downstream capability. Evidence at one layer does not imply
admission at another. Pin's `Call.block` storage is also distinct from
Adamas's explicit `CallWithBlock` wrapper.

## Current frontier

The candidate parser admits common call-block forms in selected expression
routes, including measured boolean-RHS attachment, command-call `do` attachment,
grouping, nested bodies, Case subjects, and block-wrapped receivers beneath
index writes. This is not a blanket promise that every Pin-valid postfix or
control-expression route is publicly supported. In particular, specialized
postfix/control parser corridors remain **guard-only** where the public parser
still returns typed `Unsupported`.

The clearest boundary is Pin12's 48-byte source:

```crystal
fallback() if predicate(nil) { |token| body() }
```

Pin produced the source-authentic `ParenthesizedDirect` call under postfix
`if`; the corresponding immutable Adamas tree passes source validation, but
the public parser currently reports `Unsupported` for this specialized
postfix route. That tree-level result does not promote the public syntax route.
Pin's AST attaches the block through `Call.block`; Adamas represents it with an
explicit wrapper node. Keep the association comparison at the semantic tree
level and do not conflate these layouts.

Pin12 also supplies stable raw evidence for the method-default case: a typed
method's `Def.Arg.default_value` contains a `Call` with an attached `Block`.
The earlier attempt whose receipt finalization failed remains historical; the
Pin12 retry has a stable receipt and identical raw AST output. Neither
observation proves that all method-default forms are admitted by Adamas.

## Evidence

The Pin8 raw AST measurement is
[`pin-ast.stdout.log`](</opt/mldata_ssd/adamas-v2/common-call-block-oracle-20261023-01/pin-ast.stdout.log>)
(SHA-256 `db699ce09fe849cc7fbe6a07a0f435c099529dae5d25a4eed99c7877fad4e53f`).
It records the right-hand `all?` call owning a block in a boolean expression,
the outer command call owning `do` after a boolean argument, plus brace-block
cases for receiver calls, named values, and prefix-if conditions.

Pin2's nine raw trees are at
[`pin-ast.stdout.log`](</opt/mldata_ssd/adamas-v2/common-call-block-oracle-20261023-02/pin-ast.stdout.log>)
(SHA-256 `212c8d14235b58faa14198e1db8aabbd1fece8b21df22014ea9812c190140d3d`).
The runner post-processing failed on fixture-ID naming, so retain that failed
lineage; the raw trees were independently checked for their source association.
They show inner attachment after grouping and parenthesized arguments, outer
attachment after a comma command, nested wrappers in a `do` body, brace blocks
in a Case subject and zero- or multi-argument calls, and a block-wrapped
receiver under `IndexWrite`. These are observations for those inputs, not a
complete grammar matrix.

Pin12 retry evidence is the stable
[receipt](</opt/mldata_ssd/adamas-v2/common-call-block-stale-association-pin-20261022-01-rerun-01/receipt.json>)
(SHA-256 `01b5dd301f0ba8dae7a303833aaa65421c354db4cdf084bd798aa50492dffc59`)
and raw
[AST output](</opt/mldata_ssd/adamas-v2/common-call-block-stale-association-pin-20261022-01-rerun-01/pin-ast.stdout.log>)
(SHA-256 `6794822a2de76dc12efe85e048ec8898a94a8af007f6fb99573285f5ad34eaa7`).
The postfix fixture is
[`12-parenthesized-direct-postfix-if.cr`](</opt/mldata_ssd/adamas-v2/common-call-block-stale-association-pin-20261022-01-rerun-01/fixtures/12-parenthesized-direct-postfix-if.cr>),
48 bytes, SHA-256
`8dd2ca2f5cc353d4f8ac2294b4b6764fdbcad473df95ec8eb0e826c33da20dcd`. The
method-default fixture is 121 bytes, SHA-256
`fb9a72eaa5d0b597787de0840133795f7b3dd13a30734cfeaf7774eefb485ae9`; its Pin
tree has a `Call` with an attached `Block` in `Def`'s `Arg.default_value`.

The targeted public expression/native pair passed 21 examples with no failures
or errors in
[`focused-common-expression-06/stdout.log`](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/focused-common-expression-06/stdout.log>)
(SHA-256 `2fbff00892fa4f9ebecba9436258c478974bc74bb5482f311cb5a745797d2849`).
It checks selected attachment shapes, source-authentic tree forgeries, and
whole-wrapper native refusal. It does not cover the full supported syntax
surface.

The initial public-spec RED was 6 examples, 5 failures, 0 errors; its stdout is
[`red-new-specs-01/stdout.log`](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/red-new-specs-01/stdout.log>)
(SHA-256 `0c57ab00a7dc89fd0f4c2a8ed94ffa74b28e1e74570b95363b0778ac4d0fe600`).
Later focused runs exposed accepted forged associations and source-layout
refusals, which were repaired and covered by postorder forgery tests.

The unfiltered suite now passes in
[`full-root-02/stdout.log`](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/full-root-02/stdout.log>):
3330 examples, 0 failures, 0 errors, 0 pending; rc 0 in 141.696 seconds, with
817 stable inputs and no remaining process group. Stdout SHA-256 is
`35fa26f6e929ccd37a5bfebf4ae7579881ced377be72469fc52e472fe98be870`; stderr
SHA-256 is
`1207ded943b734944c242d58e7763fcff11bfaee3d2aed7251a9d88b1885a0f7`.
The earlier `full-root-01` run exposed `//` callback-demand and special-`super`
adjacency regressions; their targeted 15-example and 7-example checks passed,
and the later full run confirms the suite is green. A 191-example migrated
focus run's lone failure was a stale expected diagnostic and is superseded by
this unfiltered result; the earlier 191/3 status is no longer current.

The v30 capture is historical. The later v31 capture read 214 live `src`/`bin`
`.cr` files and produced 202 units: 85 `Complete`, 117 `Unsupported`, and 0
`Rejected`. It preserved all 72 prior `Complete` units; 13 prior `Unsupported`
units advanced, none were removed, and two new units (context and pinned-set
forms) remain `Unsupported`. The loaded Pin profile was preserved. Its
[report](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261023-01/capture-01/probe-report.json>)
(SHA-256 `be8728c556419f8a3d0b64fd0ccd0babd0688c7e5ede947af163d6761039c39c`)
and [receipt](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261023-01/capture-01/receipt.json>)
(SHA-256 `2154c66c91971408b69aa1ea9ec213c82ef5f7361080f58b656166dfe872bbd6`)
classify the capture Stable / closure Rejected / NotReady. This diagnostic
capture does not establish source closure.

## Syntax boundary

Use four separate questions when assessing a form:

1. Does Pin parse the source and produce the observed association?
2. Does the current public Adamas parser represent that form as `Complete`?
3. Does an immutable tree authenticate its spans, children, and source layout?
4. Do a capability consumer or native lowerer support it?

Passing an earlier question does not answer a later one. A source-authentic
synthetic tree may validate even when the public parser intentionally returns
`Unsupported` for its specialized entry route.

Common call-block syntax is admitted only where the shared parser and its
selected tests demonstrate it. The immutable do-attachment boundary has two
states, `DoAttachmentBoundary::AttachHere` and
`DoAttachmentBoundary::DeferToEnclosingCall`. Command-argument parsing defers
the trailing `do` to the enclosing command call; grouping and named-argument
values begin their own attachment boundary. Nested block-body statements begin
fresh expression contexts. Brace attachment remains on its receiver-postfix
path. Do not reparent published nodes to recover a different association.

**Guard-only / currently unsupported:** specialized postfix/control parser
corridors, including the Pin12 postfix-`if` example above; unmeasured method or
Proc host forms; multiline method-block Proc headers; and any expression form
the public parser still classifies as `Unsupported`. Pin validity or immutable
tree acceptance alone does not remove these boundaries. Capability masks,
nearest-body validation, block-parameter binding, and callback semantics remain
separate consumer policies.

**Reject:** malformed wrapper/call/block geometry, stale or reordered child
references, a source tree whose wrapper attachment contradicts Pin's measured
association, and a wrapper placed directly in a non-expression slot such as an
assignment target, argument label, type/declaration field, or block-parameter
metadata. An ordinary expression descendant, such as a call receiver or index
base, may contain a wrapper only where the public grammar supports that form.

Native lowering continues to refuse `CallWithBlock` as one whole node before
lowering its payload. This is a safety boundary, not evidence of native call,
callback, or block execution.

## Verification and open obligations

The unfiltered suite passed 3330 examples with 0 failures, errors, or pending
on 817 stable inputs; Format-31 checked 31 paths. WholeAST-322 compared 322
rows: 244 matches, 44 both-refused, 32 incomparable, two known-Unsupported
gaps, and no comparable mismatch. Its controlled result retains exit 1 / status
different. The 17-row addition had 14 matches and three projector gaps (two
named-argument cases and one indexed write); all 305 prior outcomes and the raw
Pin prefix were preserved, and 92 Python checks passed. A root-authenticated
arity RED (`b16f5540…6907`) led to a three-line projector repair covered by the
current gates.

The v31 source capture remains Stable / closure Rejected / NotReady. These
checks have different scopes and do not combine into source-closure evidence;
the bounded result is **VERIFIED** within the parser, source-integrity,
regression, format, diagnostic-capture, and selected normalized-AST scope
described here. No bootstrap, native execution, or source-closure claim is
made.

The strongest current falsifiers are: a public `Complete` result with a
different Pin-measured attachment; an immutable-tree forgery with a valid
postorder arena that passes despite wrong source association; a measured
supported form refused solely by an obsolete owner mask; or native handling
that visits a child or publishes a partial artifact before whole-wrapper
refusal. Keep the Pin12 postfix case as an explicit guard-only control unless a
separate parser change and focused evidence promote it. Recursive do-boundary
validation has worst-case `O(nodes × depth)` work; this cost remains unmeasured.
