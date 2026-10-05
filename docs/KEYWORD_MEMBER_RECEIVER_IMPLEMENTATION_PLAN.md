# Contextual Keyword-Valued Receiver Members — Implementation Plan

**Status: VERIFIED within the bounded syntax and selected-AST scope.** The
measured gates below passed on the keyword-member implementation snapshot.
Full-source AST parity, semantic behavior, native support, and bootstrap remain
open.

## Implementation

The only production change is the kind-sensitive after-dot gate in
src/adamas_v2/frontend/expression_parser.cr, current SHA-256
d298071d57c251bc0af7019bd223018430df8b7dcdd3d452a7b1315dce85a56b.
Identifier handling remains on its prior path. Keyword member position admits
all 57 measured ordinary Crystal spellings and leaves the exact dedicated
suffix spellings is_a?, as, as?, responds_to?, and nil? on their existing
dispatch paths. The scanner, bare-keyword parsing, call builder, source-owned
member spans, and call forms are unchanged.

## Definition of Done and observed signals

| Gate | Command / evidence | Result |
| --- | --- | --- |
| Pin and candidate corpus | Pin02 and candidate RED02/GREEN04 captures bound to the 69-row, 13,878-byte corpus and current source manifest | Pin: 68 Accepted / 1 Rejected, 67 ASTs. Candidate GREEN04: 64 Complete / 2 Rejected / 3 Unsupported, 64 ASTs; all 57 ordinary spellings Complete. |
| Selected projection | python3.12 -B spec/frontend/check_keyword_member_receiver_projection.py --candidate-result .cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/keyword-member-contract-v2/runs/visibility-receiver-keyword-member-candidate-v2-20261005-04/candidate.result.json | Exit 0. 64 exact pairs / 578 Pin nodes: 63 non-Return pairs (569 nodes) and one Return pair (9 nodes); 61 receiver-Call cases plus two dedicated suffix controls within the non-Return group. Five non-Complete status/diagnostic guard rows passed; source/span/CallForm and Return falsifiers passed. Checker validation record SHA-256 97f51e9aaa1f4a1af712330ecb31cce539e487c91f3cb2899b642873366ad64d; checker stdout SHA-256 99a3bdbd68617f5d61e54a3af39c6f04dd29ed067f0518d4f05cf6f0fff1a25a. |
| Focused parser | Pinned Crystal 1.21.1, six explicit parser specs including keyword-member and nil-predicate coverage | 76 examples; zero failures, errors, or pending. Record SHA-256 cc643726acfc6921c781de19a23d6515168982cc956edc5f89ef88511ebe7849. |
| Native boundary | Pinned Crystal 1.21.1 native fail-closed spec | 34 examples passed. This confirms the unsupported consumer boundary; it does not admit native execution. Record SHA-256 8dbd85480c6f30d9d9f5e0b58198cb83c584417ebd3e52722832f86bfd54a4cd. |
| Formatting | Pinned Crystal tool format --check on the three changed Crystal targets | Exit 0. Record SHA-256 03d3352161b84345b99d04cb2fa0f0247546d6f183dfba5c2b47e2b0aad8504b. |
| Full public specs | Pinned Crystal 1.21.1; explicit 46-spec roster | 830 examples; zero failures, errors, or pending. Record SHA-256 d141ecb62de421c5017c0a952c9ada79e4cb47917621dc18750a0be2b5f3dd62; stdout SHA-256 b9e7361c468b1b119ac4b089a19a915afacb30ded4202c50fd8ffcc16379460f. |
| Source status | Fresh visibility-receiver-class-variable-source-v1 closure comparison | 59 Pin-accepted sources / 636,343 bytes; candidate 7 Complete / 52 Unsupported / 0 Rejected. Result SHA-256 ae693db8ee89eb283bef9cc35704feaf79bf36e4740e667140265aa9d37454a9; all full-source parity/projection fields remain open. |

Root independently authenticated the selected projection, current source
manifest and closure run, test inputs/results, and the scoped adversary
assessment. Its verdict is ROBUST within the measured syntax, selected
projection, and fail-closed boundaries.

## Regression and recovery

The first full-suite run remains historical evidence: 830 examples, one
failure at the legacy value.nil?? unsupported boundary. The scanner was
measured to emit Identifier nil? at [58,62) followed by an opaque
LexUnsupported suffix, so the correction now preserves all Identifier
spellings on the old path and restricts the five exclusions to Keyword token
kind. A four-case follow-up passed, then the explicit full roster passed.
Record the failure as history; do not present it as a current blocker.

Pin capture attempt 01 failed before parsing because a generated path exceeded
the filesystem name limit. Candidate capture attempt 01 failed during Crystal
prototype compilation on JSON hash parsing ambiguity. The corrected captures
are the Pin02 and candidate GREEN04 records. These infrastructure failures are
not parser observations.

The current source-status witness nominal_prefix_resolver.cr advances from
candidate Rejected to Unsupported at [790,791), while Pin accepts it. The
candidate still does not provide the whole-file AST, so this transition is
status-only.

## Rollback, invalidation, and next frontier

Rollback is limited to the after-dot Keyword admission predicate in
expression_parser.cr. Reopen this slice if an ordinary spelling disagrees
with Pin, a bare keyword enters generic receiver-call parsing, a dedicated
Keyword suffix reaches the generic branch, the legacy Identifier nil? boundary
changes, or a projected member span/call form differs.

Refresh the affected corpus/checker/captures when the parser, scanner
inventory, Pin toolchain, fixtures, normalizer, or source manifest changes.
The current 59-source result is status-only and expires on changes to its
manifested sources or tools. The next possible &. shorthand-block work remains
proposed and unmeasured. Full Crystal 1.21.1 syntax/stdlib coverage,
whole-source AST parity, semantics, runtime, native execution, and
S0 → S1 → S2 → S3 are still open.
