# Shared Decimal Float Literal SDD

**Status: VERIFIED within the measured source-owned literal and expression
grammar, payload/source-ownership guards, explicit native refusal, formatting,
and pinned regression scope.** This slice adds source-owned decimal floating
literals to Adamas's shared lexer and expression parser. It does not admit
static-array type suffixes or perform numeric conversion.

## Admitted behavior

- Unsuffixed decimal fractions and decimal exponents default to `Float64`.
- Exact lowercase `_f32` and `_f64` suffixes select the payload kind.
- A leading sign is retained in the same numeric token when adjacent to digits.
- Digit separators are accepted only within digit runs and removed from the
  normalized `NumberLiteral.value`; the payload retains the exact source
  spelling, kind, and span.
- Parse acceptance is textual. The parser does not convert to host float types,
  check overflow, or infer integer payloads from float-looking values.
- Float tokens append to the token enum; existing token and syntax-kind
  ordinals stay unchanged. Integer-only scalar lowering refuses the float
  payload with `UnsupportedSyntax`.

## Shared expression composition

In ordinary additive-expression positions, float literals compose as typed
operands of binary `+` and `-`. Pin parses `1.5+2.5`, `1.5-2.5`, and mixed
`1+2.5` as operator calls; their numeric children retain their source-owned
integer or float payloads. This is syntax only and does not evaluate the
operation. Pin parses `consume 1.5+2.5`, `consume 1.5 + 2.5`,
`consume 1.5 +2.5`, `consume 1.5+ 2.5`, and `consume 1 + 2.5` as one command
argument containing a binary operator call. Standalone command arguments
`consume +1.5` and `consume -1.5` retain each sign in the float token.

Pin distinguishes compact and one-gap control-transfer forms: `return+1.5`
parses as an outer `+` call whose left child is an empty `return`, while
`return +1.5` parses as `return` with a signed float payload. The same shapes
hold for `break` and `next` in a loop body. A second gap is rejected: Pin raises
`Crystal::SyntaxException: void value expression` for `return + 1.5`,
`break + 1.5`, and `next + 1.5`; these forms remain outside the admitted
grammar.

## Rejected and stopping behavior

Leading-dot and trailing-dot fractions, leading-zero decimal forms, malformed
exponents or separators, `_f16`, uppercase suffixes, and integer suffixes on
fractional forms are rejected. One separator immediately before `e/E` is
accepted (`1_e2`, `1.2_e3`); a separator after the exponent marker or sign is
rejected (`1e_2`, `1e+_2`). The scanner stops before ranges and member access:
`1.2..3.4` has float endpoints, while `1.e2` and `1._5` remain integer
receivers followed by member access. A parsed float may not absorb identifier
continuations or parentheses into its token. Binary and octal fraction and
float-suffix forms remain rejected. Hexadecimal spellings such as `0x10_f32`
remain in the existing integer grammar, where `f32` is hexadecimal digits.
For float-shaped contiguous-leading-zero spellings such as `01.0` and `01e2`,
the float recognizer yields to the existing integer scanner, preserving its
`LeadingZeroInteger` diagnostic priority. The legacy integer diagnostic span
remains intact (`01_0` reports `01`); grouped zero-leading forms such as
`0_0` remain rejected by the existing numeric scanner.

Static-array suffixes such as `T[1.5]`, type-length ownership, constant-size
semantics, and arbitrary expressions in a static-array type-length position
remain outside this slice. This boundary does not exclude ordinary float
arithmetic described above.

## Falsifiers

The focused spec checks source spelling/span authentication, mutually
exclusive integer and float payloads, token reconstruction, ranges/member
stops, malformed forms, command/yield arguments, and explicit native refusal.
Pinned Crystal 1.21.1 probes under
`/opt/mldata_ssd/adamas-v2/nonempty-typed-array-expression-20261024-01`:
`pin-float-exponent-separator.cr` (SHA-256
`0955e80b2bd77e4f6d65bb1c72ad0b1617b6e7abc975710f8f853cf7705db8cb`; stdout
SHA-256 `41aa4e6dc8845f43aa42c1b656c6cf73324c7872299c11a1f114d82ce8c2ef9a`)
and `pin-float-radix-boundary.cr` (SHA-256
`aecaf03f3452424ef788ce2537a00848c677c1bb2169d74e15dfd5ddde9b3146`; stdout
SHA-256 `361515e9f4349b705590ca9420b0c017214d697bcc8a4fb1471add4c42e888ae`).
The 19-case signed-expression AST probe is
`/opt/mldata_ssd/adamas-v2/float-signed-expression-audit-20261024-01/pin_signed_float_ast_boundary_probe_v2.cr`
(SHA-256 `aad687c5e122308ae779703fadbf566550ea8f807001d7f08403e46b7896f17a`);
its stdout SHA-256 is
`c181ac2629e05c756fce052c0d30a712baac4ced57e2d4bee32703220f0a577d` and
receipt SHA-256 is
`4b15f53d1df44fccbb4fa1ba07df12354ffbd6a76ba5309ef06a79ac495b8034`. It
records the additive, command-spacing, signed-atom, transfer-spacing, and
full-space rejection AST boundaries above. The focused float slice on the
996e-based source reports 67 examples, 0 failures, 0 errors, and 0 pending
(receipt SHA-256
`45fc500277fee7e532f734a8458a0b2a750b793361aa72383c49d510a3565caf`; stdout
SHA-256 `c66e700937705b29b751338bab6b1d26dec05c5ede95373acad48239b2f59b5a`;
stderr SHA-256
`0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`). The composed full-suite gate at source revision
`94440134a835351bd40978f0bc310bdb1ff5d389+decimal-float-composed-v1+six-spec-repair-v4`
passed 3,960 examples with 0 failures, 0 errors, and 0 pending. Crystal format
checked the exact 31 changed `.cr` paths. All 2,624 mapped input rows matched
the frozen effective manifest, and the before/after input maps are identical
(SHA-256 `56f99ba28f168a4a6813ee24f673ba44eb3aabcd7b5f980a151e312f1f492a1d`).
The full receipt is
`/Volumes/Nata's Data/MLData/adamas-v2/float-composed-red-repaired-packet-20261024-01/runs/full-suite-02/receipt.json`
(SHA-256 `c4e2c16b08babba7fc4a5106b92bc40af2f6922a44e492452f04266b59c166d9`);
the root audit is
`/Volumes/Nata's Data/MLData/adamas-v2/float-composed-red-repaired-packet-20261024-01/root-full-audit.json`
(SHA-256 `dac3669e26c6e9c99e6281bc01b047ae94bbe687daf1a2b50f436f5d508153e1`);
the test stdout is
`/Volumes/Nata's Data/MLData/adamas-v2/float-composed-red-repaired-packet-20261024-01/runs/full-suite-02/stdout.log`
(SHA-256 `eb21334da3fd80c78177e11ba50fbe91589c6663dbb2447aed08c0492c67f3ca`).

The strongest counterexample is any accepted float that is published with an
integer payload, loses its source span/spelling, absorbs a range/member token,
or enters integer-only native output.

Root review is **ROBUST within the measured parser, expression shape, source
payload/ownership, explicit native refusal, formatting, and regression scope**.
This does not establish float evaluation, complete Crystal parsing or source
compatibility, general compiler coverage, or S0-S3 bootstrap support.
