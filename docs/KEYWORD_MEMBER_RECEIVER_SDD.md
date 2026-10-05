# Contextual Keyword-Valued Receiver Members

**Status: VERIFIED within the bounded syntax and selected-AST scope.** The
parser change, focused/native/full/format gates, selected AST comparison, and
fresh 59-source status comparison passed; root independently authenticated
the final captures and judged the slice ROBUST within this scope. This is one
syntax-only increment within the full Crystal 1.21.1 S0 → S1 → S2 → S3 goal.

## Contract

In ordinary receiver-dot member position, preserve the existing Identifier
path and admit each Pin-supported Keyword spelling through the existing
receiver Call construction. Do not route the exact Keyword spellings
is_a?, as, as?, responds_to?, or nil? through that generic branch; their
dedicated suffix dispatch remains in place. This exclusion is token-kind
sensitive: an Identifier is still admitted by its old path even when its
text equals a protected spelling. Preserve source-owned member spans, call
forms, trivia rules, scanner classification, and bare-keyword behavior.

The change is limited to receiver-dot member recognition in
src/adamas_v2/frontend/expression_parser.cr. It adds no bare-keyword grammar,
member resolution, call semantics, execution, native lowering, or &. support.
The possible &. shorthand-block frontier remains proposed and unmeasured.

## Measurements

The frozen corpus has 69 rows, 68 AST selectors, and 13,878 source bytes
(SHA-256 05f8ba35d4ab7e3f67f02a4cb329dbe37abb56ea4403478b6c5759284369e38b).
The candidate and Pin keyword inventories each contain 62 spellings; all 57
ordinary spellings outside the five dedicated suffixes are measured.

Pin 1.21.1 accepted 68 rows and rejected one, with 67 AST payloads. It
accepted all 57 ordinary spellings and all five suffix controls. Bare select
was rejected with Crystal::SyntaxException, “invalid select when expression:
must be an assignment or call”; bare return and the real source witness were
accepted. Pin record SHA-256
f2a5c89da9e97f5030b417486b76e63bf4e17091f296a5343c4c7b6e8d3fcc73; result
SHA-256 0f1647bd8a668ac8a27032a0ac594c0b7e36b621ebba25cb13c8539fa9eb8503.

Candidate RED02 reported 5 Complete / 62 Rejected / 2 Unsupported; all 57
ordinary spellings failed at the receiver-dot member gate. Candidate GREEN04
reported 64 Complete / 2 Rejected / 3 Unsupported and emitted 64 ASTs. All 57
ordinary spellings completed. Bare select stayed Unsupported at [104,110);
bare return completed. The real nominal_prefix_resolver.cr source witness
advanced from Rejected to Unsupported at [790,791), with “method expression
token is outside the SourceSpan slice.” It is status-only and does not imply
whole-file AST parity.

GREEN04 record SHA-256
bfa2fcbf978d6a56fec8a01fa725d18277418ab0dd634ed8ed34fc7aaf250403;
candidate result SHA-256
2e78d5749bc1d07f12e9b1c1c38a67e11571190b08d14b00df778364254ec0d3; raw
stdout SHA-256
072bd8a177c1a7494160b139dca1b3e20ce201d37db13b2644f62b4fcf70fd60.

The projection checker passed against GREEN04. It reports 64 exact selected
pairs / 578 Pin nodes: 63 non-Return pairs / 569 nodes plus a separate full
Return pair / 9 nodes. The 63 non-Return pairs use 61 receiver-Call cases and
two dedicated suffix controls; they are not 63 generic Calls. Five
non-Complete status/diagnostic guard rows passed; source/span/CallForm and
Return falsifiers passed. The bare-select row and production
source witness are status-only. Root independently reran the checker with
exit 0; its validation record is
97f51e9aaa1f4a1af712330ecb31cce539e487c91f3cb2899b642873366ad64d and its
stdout SHA-256 is
99a3bdbd68617f5d61e54a3af39c6f04dd29ed067f0518d4f05cf6f0fff1a25a. The
checker command is python3.12 -B
spec/frontend/check_keyword_member_receiver_projection.py --candidate-result
PATH, where PATH is the GREEN04 candidate.result.json. Whole-source AST parity
remains open.

Focused parser specs passed with 76 examples. Native fail-closed specs passed
with 34 examples; this verifies rejection at the bounded consumer boundary,
not native support. The explicit 46-file public-spec roster passed 830
examples with zero failures, errors, or pending. The pinned formatter passed
on the three changed Crystal targets; the separate 13-path full-suite
inventory is not a formatter run.

The first full-suite attempt remains preserved as a historical failure:
830 examples, one failure in the legacy value.nil?? unsupported-boundary
case. A four-case token-kind RED probe found the cause: the scanner emits
Identifier nil? at [58,62), then an opaque LexUnsupported suffix at [62,74),
not a standalone Question token. The kind-sensitive correction preserves the
old Identifier path and excludes the five spellings only when token kind is
Keyword. The later bounded probe passed all four controls. This correction
and the full GREEN02 run close that regression within the tested scope.

## Source-closure boundary

The fresh visibility-receiver-class-variable-source-v1 comparison contains
59 Pin-accepted sources / 636,343 bytes. Candidate status is 7 Complete / 52
Unsupported / 0 Rejected; Pin accepted all 59. The refreshed manifest has
physical SHA-256
1cff7937c68c6a29f2f84451bc801506365399edca934677a7862d017adf04a4,
embedded identity
4415727da3e0a52df81c4c104fe9e8b15e2c84097089206f7cd9e5e2e8803034, and
closure SHA-256
2dee7ad13acb5100760d4a6e67536a788d1e9101dc12e28cea48184137f4d2db. Result
SHA-256
ae693db8ee89eb283bef9cc35704feaf79bf36e4740e667140265aa9d37454a9.
Root independently authenticated the 54 tool identities, all 59 live source
members and stable snapshots, the byte-identical copied manifest, all three
child records and raw outputs, and the status/node-count crosswalk. The
candidate status remains 7 Complete / 52 Unsupported / 0 Rejected; Pin
accepted all 59. Member parity and full-projection fields remain open.

## Guards and decay

The strongest tested counterexamples are bare keywords, the five dedicated
suffix dispatches, the legacy Identifier nil? plus unsupported suffix
boundary, malformed/full-suite regression controls, and the real production
source witness. Any ordinary spelling rejected by Pin, a bare keyword routed
through generic member parsing, a protected Keyword suffix falling through
to generic Call construction, a changed legacy Identifier path, or a source
span/call-form mismatch falsifies this contract.

Pin attempt 01 failed before parsing because its generated path exceeded the
filesystem name limit. Candidate attempt 01 failed during prototype
compilation on Crystal JSON hash parsing ambiguity. Neither produced
behavioral evidence; both raw attempts are preserved. Evidence decays when
the parser, scanner keyword inventory, corpus, Pin toolchain, fixtures,
checker, or source manifest changes. Full-source parity, semantic behavior,
native execution, complete Crystal/stdlib support, and bootstrap remain open.
