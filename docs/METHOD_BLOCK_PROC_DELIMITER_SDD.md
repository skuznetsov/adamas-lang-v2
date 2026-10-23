# Method-Block Proc Output Delimiter

**Status: VERIFIED within the measured parser, source-layout integrity,
regression, format, and diagnostic-capture scope below.** This slice concerns
the line break between a completed Path output in a method block Proc formal
and the method signature's closing `)`. Pin grammar, Adamas public-parser
support, and downstream capability are separate claims.

## Admitted form and tree contract

In the measured receiver-free nominal class/module method routes, a named or
anonymous block formal may end its typed Proc output with a Path, followed by
LF and then the signature close. The observed forms include a named
one-input formal (`&callback : StatementContext -> NodeRef`) and an anonymous
zero-input formal (`& : -> Int32`); a typed ordinary formal may precede a
typed one-input block formal.

The candidate `MethodBlockParameter`, `ProcType`, and output `Path` spans end
at the Path's final byte. LF and `)` are not absorbed into those spans. The
enclosing `MethodSignature` span owns the LF, close, and any method result
Path. The named block variable remains bound in the method body; an anonymous
formal does not create that binding. Source-authenticated mutation checks
reject forged formal, Proc, and signature spans that absorb or omit these
delimiters.

This is a narrow statement about the existing nominal method-signature route,
not a new free-function or general Proc-type admission. The free-function
block-formal host remains `Unsupported`. In the tested LF-before-close cases,
wildcard or omitted outputs, an untyped ordinary parameter before the block
formal, CRLF or a comment before `)`, a newline inside the Proc type, and
composed outputs such as `Array(NodeRef)` remain typed `Unsupported`. The
same-line omitted-output baseline is `Complete`. A missing close and non-final
or duplicate block formals remain `Rejected`.

## Verification and limits

The focused delimiter spec passed 7 examples with no failures or errors. The
unfiltered suite passed 3,337 examples with no failures, errors, or pending;
both runs used the pinned Crystal 1.21.1 binary and had 818 unchanged inputs.
Format-03 passed on the two parser files and this spec. The full suite is a
regression signal for the repository state, not proof of general Crystal
compatibility.

The postpatch-02 boundary packet contains 22 source decisions. Four prior LF
frontiers advanced from `Unsupported` to `Complete`; the missing-close control
is `Rejected`. Its repeated-LF case parses in Pin and is `Complete` in the
candidate, while LF before a comma is a Pin syntax error and candidate
`Rejected`. The packet supports these source-layout boundaries; it does not
assert normalized AST equality between Pin and the candidate.

The v32 diagnostic capture is **Stable / closure Rejected / NotReady** at 202
units: 85 `Complete`, 117 `Unsupported`, 0 `Rejected`. It preserves all 85
prior `Complete` units; seven former LF diagnostics advance. It has the same
202-URI set as v31, with no units added or removed. This capture is a parser
diagnostic census, not a closure, runtime, native-execution, or bootstrap
check. The first remaining source diagnostic is the mutex expression at
`[2164,2165)`; that location is not a cause analysis.

To replay the focused check, use the repository's pinned Crystal 1.21.1,
`scripts/test.py`, and a fresh private temporary directory:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B scripts/test.py \
  --crystal /Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --temp-root /opt/mldata_ssd/adamas-v2/proc-delimiter-replays -- --error-trace \
  spec/frontend/method_block_proc_delimiter_spec.cr
```

Refresh the focused, format, full-suite, and affected source-capture checks
after changes to method parameter parsing, Proc type parsing, source-span
validation, this spec, the pinned compiler/profile, or the capture runner.
The next planned grammar frontier is mixed local/instance-variable
multi-assignment in an authenticated `ControlBody`; its design is pending and
no support is claimed here.

## Evidence

- Focused result: [result JSON](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/proc-delimiter-green-02/result.json>), SHA-256 `4130a95d202b24fbd5bafd4c35cd47b0152d270162ab6eedf18fcf5ad376ccab`.
- Full result: [result JSON](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/proc-delimiter-full-01/result.json>), SHA-256 `08a7f4addd07682342b87a895f5340c5104bfcf00960fa71a7036f1e59c3abc6`.
- Format: [Format-03 receipt](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/proc-delimiter-format-01/receipt.json>), SHA-256 `c03929e71e2e5537e58f947f01172b158eeac8fd0b5d10606c70c87b33ba365a`.
- Pin boundary packet: [postpatch-02 receipt](</opt/mldata_ssd/adamas-v2/method-block-proc-header-newline-20261023-01/postpatch-02/receipt.json>), SHA-256 `56634aaa3a390999218254d2056795c4195d2b15dc44b375761e4f505034f354`; [root audit](</opt/mldata_ssd/adamas-v2/method-block-proc-header-newline-20261023-01/postpatch-02/root-audit.json>), SHA-256 `eb041bc72d6556dc4e95d8ebab6679521be81b1b6104326c1d5faab161504119`.
- Diagnostic capture: [v32 report](</opt/mldata_ssd/adamas-v2/method-block-proc-source-capture-20261023-01/capture-01/probe-report.json>), SHA-256 `8899d09f8c2f7f0d704971ef73c8485fb663beaa8e77969fc88117a60f4ad027`; [receipt](</opt/mldata_ssd/adamas-v2/method-block-proc-source-capture-20261023-01/capture-01/receipt.json>), SHA-256 `bebb7c6656dad8339eb0ac271fc37b9feff4b0ca089887a8c5cd72f26c9b1839`; [root audit](</opt/mldata_ssd/adamas-v2/method-block-proc-source-capture-20261023-01/root-audit-v32.json>), SHA-256 `b970b6796634535c06bfe7de34f2de46479554bde99fdcd2fffa3d743c87caf8`.
